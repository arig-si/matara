defmodule Matara.Execution.WorkbenchesTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures
  import Matara.WorkbenchProvidersFixtures

  import MataraWeb.ScriptedWorkbenchProvider,
    only: [offer: 3, workbench: 4]

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkerSupervisor
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  setup do
    start_supervised!(Dispatcher)

    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(WorkerSupervisor),
          do: DynamicSupervisor.terminate_child(WorkerSupervisor, pid)
    end)

    port = ScriptedWorkbenchProvider.start_server!()
    provider = workbench_provider_fixture(@owner, %{name: "home"})

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, provider, %{"name" => "t"})

    WorkbenchProviders.subscribe_to_workbench_provider(provider.id)
    %{port: port, provider: provider, token: token, subscribers: WorkSubscribers.all()}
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

  defp open_blockers(id) do
    WorkSubscribers.run(WorkSubscribers.all())
    Work.get_work_item!(WorkerScope.scope(id), id).blockers
  end

  test "a Work Item waits for an offer, says why, and is placed when one appears", ctx do
    id = work_item(ctx.provider, %{"gpu" => "nvidia"})
    Execution.ensure_work_item(id)
    Dispatcher.settle()

    assert {:ok, "no Workbench Provider offers a Workbench"} = Execution.explain_wait(@owner, id)

    pid = connect(ctx, [offer("plain", %{}, 1)])

    waited =
      Enum.find_value(1..50, fn _try ->
        Dispatcher.settle()
        reason = Execution.explain_wait(@owner, id)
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

    assert {:error, :not_found} = Execution.explain_wait(@owner, id)
    assert {:ok, [%{state: :creating, offer: "gpu"}]} = Execution.list_workbenches(@owner)

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => workbench(wb, "gpu", "ready", "docker:1")
    })

    assert_receive {:from_matara, "agent/start",
                    %{"workbenchId" => ^wb, "harness" => "claude-code"}}

    assert {:ok, %{reference: "docker:1", state: :ready}} =
             Execution.fetch_workbench_for_work_item(@owner, id)
  end

  test "a Workbench that fails is destroyed and raises a Blocker", ctx do
    id = work_item(ctx.provider)
    pid = connect(ctx, [offer("a", %{}, 1)])
    Execution.ensure_work_item(id)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => Map.put(workbench(wb, "a", "failed", "r"), "message", "no disk")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    Process.sleep(100)
    assert [%{reason: "workbench_failed", detail: "no disk"}] = open_blockers(id)
    assert {:ok, []} = Execution.list_workbenches(@owner)
  end

  test "a Workbench that is not ready in time raises a Blocker", ctx do
    id = work_item(ctx.provider)
    connect(ctx, [offer("a", %{}, 1)])
    Execution.ensure_work_item(id)

    assert_receive {:from_matara, "workbench/destroy", _}, 2_000
    Process.sleep(100)
    assert [%{reason: "workbench_failed"}] = open_blockers(id)
  end

  test "an agent that cannot be started destroys the Workbench and raises a Blocker", ctx do
    id = work_item(ctx.provider)
    pid = connect(ctx, [offer("a", %{}, 1)])
    ScriptedWorkbenchProvider.script(pid, "agent/start", {:error, -32_003, "Unsupported Harness"})
    Execution.ensure_work_item(id)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => workbench(wb, "a", "ready", "r")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    Process.sleep(100)
    assert [%{reason: "agent_start_failed"}] = open_blockers(id)
  end

  test "an offer's capacity counts the Workbenches Execution holds", ctx do
    first = work_item(ctx.provider)
    second = work_item(ctx.provider)
    connect(ctx, [offer("a", %{}, 1)])

    Execution.ensure_work_item(first)
    assert_receive {:from_matara, "workbench/create", _}
    Execution.ensure_work_item(second)
    Dispatcher.settle()

    assert {:ok, "every offer that carries the required labels is full"} =
             Execution.explain_wait(@owner, second)
  end
end
