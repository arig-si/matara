defmodule Matara.Execution.ResumeTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents, only: [watch: 2]
  import Matara.ExecutionFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.Ids
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedAgent

  @owner %Scope{kind: :user, role: :owner}

  setup do
    setup_execution()
  end

  defp drop(provider) do
    GenServer.stop(provider)
    assert_receive {:workbench_provider, _, :disconnected}
  end

  test "a provider that connects has its unknown Workbenches destroyed", ctx do
    watch([:workbench_cleanup, :stop], %{provider_id: to_string(ctx.provider.id)})
    id = work_item(ctx.provider)
    {old_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(ctx, provider)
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
    id = work_item(ctx.provider)
    wb = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    :ok = WorkerScope.assign(id)
    WorkSubscribers.run(WorkSubscribers.all(ctx.options))

    {:ok, agent} = ScriptedAgent.start_link(self(), [])

    connect_agent(ctx, agent,
      script: %{
        "workbench/list" =>
          {:ok, %{"workbenches" => [workbench(to_string(wb), "general", "ready", "r")]}}
      }
    )

    Dispatcher.resync(ctx.options)

    wb = to_string(wb)
    assert_receive {:from_matara, "agent/start", %{"workbenchId" => ^wb}}
    assert_receive {:from_matara, "agent/attach", %{"workbenchId" => ^wb, "lastReceived" => 0}}
    assert_receive {:prompt, _}
    refute_received {:from_matara, "workbench/create", _}
    assert {:ok, [%{id: _}]} = Execution.list_workbenches(@owner)
  end

  test "a recorded Workbench the provider no longer has is replaced", ctx do
    id = work_item(ctx.provider)
    gone = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: gone,
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    {_agent, _provider} =
      start_agent(ctx, script: %{"workbench/list" => {:ok, %{"workbenches" => []}}})

    Dispatcher.resync(ctx.options)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => created}}
    assert created != to_string(gone)
  end
end
