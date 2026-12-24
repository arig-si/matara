defmodule Matara.Execution.WorkbenchesTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  import MataraWeb.ScriptedWorkbenchProvider,
    only: [offer: 3, workbench: 4]

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.Work
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  setup tags do
    overrides = Keyword.new(Map.take(tags, [:wakeups?]))
    setup_execution([timings: Map.get(tags, :timings, [])] ++ overrides)
  end

  defp connect(ctx, offers) do
    pid = ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token, offers: offers)
    ScriptedWorkbenchProvider.script(pid, "workbench/create", {:ok, %{}})
    ScriptedWorkbenchProvider.script(pid, "workbench/destroy", {:ok, %{}})
    ScriptedWorkbenchProvider.script(pid, "agent/start", {:ok, %{}})
    ScriptedWorkbenchProvider.script(pid, "agent/attach", {:ok, %{"lastReceived" => 0}})
    assert_receive {:workbench_provider, _, {:offers, _}}
    pid
  end

  defp open_blockers(_ctx, id) do
    WorkSubscribers.run(WorkSubscribers.all())
    Work.get_work_item!(WorkerScope.scope(id), id).blockers
  end

  test "a Work Item waits for an offer, says why, and is placed when one appears", ctx do
    id = work_item(ctx.provider, %{"gpu" => "nvidia"})
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)

    assert {:ok, "no Workbench Provider offers a Workbench"} =
             Execution.explain_wait(@owner, id, ctx.options)

    pid = connect(ctx, [offer("plain", %{}, 1)])

    waited =
      Enum.find_value(1..50, fn _try ->
        Dispatcher.settle(ctx.options)
        reason = Execution.explain_wait(@owner, id, ctx.options)
        reason == {:ok, "no offer carries gpu=nvidia"} || (Process.sleep(20) && nil)
      end)

    assert waited

    ScriptedWorkbenchProvider.script(
      pid,
      "offers/list",
      {:ok, %{"offers" => [offer("gpu", %{"gpu" => "nvidia"}, 1)]}}
    )

    ScriptedWorkbenchProvider.notify(pid, "offers/changed")
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb, "offer" => "gpu"}}

    assert {:error, :not_found} = Execution.explain_wait(@owner, id, ctx.options)
    assert {:ok, [%{state: :creating, offer: "gpu"}]} = Execution.list_workbenches(@owner)

    WorkSubscribers.run(WorkSubscribers.all())

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => workbench(wb, "gpu", "ready", "docker:1")
    })

    assert_receive {:from_matara, "agent/start",
                    %{"workbenchId" => ^wb, "harness" => "claude-code"}}

    assert {:ok, %{reference: "docker:1", state: :ready}} =
             Execution.fetch_workbench_for_work_item(@owner, id)
  end

  @tag wakeups?: false
  test "a Workbench that fails is destroyed and raises a Blocker", ctx do
    id = work_item(ctx.provider)
    pid = connect(ctx, [offer("a", %{}, 1)])
    Execution.ensure_work_item(id, ctx.options)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => Map.put(workbench(wb, "a", "failed", "r"), "message", "no disk")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000
    assert [%{reason: "workbench_failed", detail: "no disk"}] = open_blockers(ctx, id)
    assert {:ok, []} = Execution.list_workbenches(@owner)
  end

  @tag timings: [ready_after: 300]
  test "a Workbench that is not ready in time raises a Blocker", ctx do
    id = work_item(ctx.provider)
    connect(ctx, [offer("a", %{}, 1)])
    Execution.ensure_work_item(id, ctx.options)

    assert_receive {:from_matara, "workbench/destroy", _}, 2_000
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000
    assert [%{reason: "workbench_failed"}] = open_blockers(ctx, id)
  end

  test "an agent that cannot be started destroys the Workbench and raises a Blocker", ctx do
    id = work_item(ctx.provider)
    pid = connect(ctx, [offer("a", %{}, 1)])
    ScriptedWorkbenchProvider.script(pid, "agent/start", {:error, -32_003, "Unsupported Harness"})
    Execution.ensure_work_item(id, ctx.options)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}

    WorkSubscribers.run(WorkSubscribers.all())

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => workbench(wb, "a", "ready", "r")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000
    assert [%{reason: "agent_start_failed"}] = open_blockers(ctx, id)
  end

  @tag wakeups?: false
  test "an offer's capacity counts the Workbenches Execution holds", ctx do
    first = work_item(ctx.provider)
    second = work_item(ctx.provider)
    connect(ctx, [offer("a", %{}, 1)])

    Execution.ensure_work_item(first, ctx.options)
    assert_receive {:from_matara, "workbench/create", _}
    Execution.ensure_work_item(second, ctx.options)
    Dispatcher.settle(ctx.options)

    assert {:ok, "every offer that carries the required labels is full"} =
             Execution.explain_wait(@owner, second, ctx.options)
  end

  test "deleting a Workbench deletes its ACP link and retransmission buffer", ctx do
    id = work_item(ctx.provider)
    wb = Matara.Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    AcpLinks.insert(to_string(wb), id)
    assert AcpLinks.fetch(to_string(wb))

    Workbenches.delete(wb, Matara.Extensions.ConnectionManager)

    assert AcpLinks.fetch(to_string(wb)) == nil
  end

  test "a record holds the longest offer and reference the wire allows", ctx do
    id = work_item(ctx.provider)

    assert {:ok, _} =
             Workbenches.insert(
               id: Matara.Ids.new_workbench_id(),
               work_item_id: TypeID.from_string!(id),
               provider_id: ctx.provider.id,
               offer: String.duplicate("o", 256),
               reference: String.duplicate("r", 1_000),
               state: :ready
             )
  end
end
