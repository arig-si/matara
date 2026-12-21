defmodule Matara.Execution.ResumeTest do
  use Matara.DataCase, async: false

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

  defp worker(id), do: :sys.get_state(Dispatcher).workers[id]

  defp last_seq(last \\ 0) do
    receive do
      {:from_matara, "agent/message", %{"seq" => seq}} -> last_seq(max(last, seq))
    after
      200 -> last
    end
  end

  defp running_agent(ctx) do
    id = work_item(ctx.provider)
    {agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id)
    wb = make_ready(provider)
    assert_receive {:from_matara, "agent/attach", _}
    assert_receive {:prompt, _}
    %{id: id, agent: agent, provider: provider, wb: wb, last: last_seq()}
  end

  defp gone_unless_first(%{"lastReceived" => 0}), do: {:ok, %{"lastReceived" => 0}}
  defp gone_unless_first(_params), do: {:error, -32_006, "Messages gone"}

  defp drop(provider) do
    GenServer.stop(provider)
    assert_receive {:workbench_provider, _, :disconnected}
  end

  test "a provider that connects again gets what it has not received, after an attach with the last number received",
       ctx do
    run = running_agent(ctx)
    drop(run.provider)

    line = ~s({"jsonrpc":"2.0","method":"ping"})
    assert :ok = GenServer.call(worker(run.id), {:write, line})

    provider = connect_agent(ctx, run.agent, attach: {:ok, %{"lastReceived" => run.last}})
    ScriptedAgent.attach(run.agent, provider)

    assert_receive {:from_matara, "agent/attach", %{"workbenchId" => wb, "lastReceived" => seen}}
    assert wb == run.wb and seen > 0

    seq = run.last + 1

    assert_receive {:from_matara, "agent/message", %{"seq" => ^seq, "message" => ^line}}, 1_000
    refute_receive {:from_matara, "workbench/create", _}, 100
  end

  test "an agent that cannot be attached again is started again and prompted again", ctx do
    run = running_agent(ctx)
    drop(run.provider)
    ScriptedAgent.reset(run.agent)

    connect_agent(ctx, run.agent, attach: &gone_unless_first/1)

    assert_receive {:from_matara, "agent/start", %{"workbenchId" => wb}}
    assert wb == run.wb
    assert_receive {:from_matara, "agent/attach", %{"lastReceived" => 0}}

    assert_receive {:from_matara, "agent/message", %{"seq" => 1}}
    assert_receive {:prompt, _}
  end

  test "a provider that connects has its unknown Workbenches destroyed", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id)
    wb = make_ready(provider)
    assert_receive {:prompt, _}
    drop(provider)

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
    refute_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 200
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
    WorkSubscribers.run(WorkSubscribers.all())

    {:ok, agent} = ScriptedAgent.start_link(self(), [])

    connect_agent(ctx, agent,
      script: %{
        "workbench/list" =>
          {:ok, %{"workbenches" => [workbench(to_string(wb), "general", "ready", "r")]}}
      }
    )

    Dispatcher.sweep()

    wb = to_string(wb)
    assert_receive {:from_matara, "agent/start", %{"workbenchId" => ^wb}}
    assert_receive {:from_matara, "agent/attach", %{"workbenchId" => ^wb, "lastReceived" => 0}}
    assert_receive {:prompt, _}
    refute_receive {:from_matara, "workbench/create", _}, 100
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

    Dispatcher.sweep()

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => created}}
    assert created != to_string(gone)
  end
end
