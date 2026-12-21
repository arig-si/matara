defmodule Matara.Execution.WorkbenchesTest do
  use Matara.DataCase, async: false

  import Matara.WorkbenchProvidersFixtures
  import Matara.WorkFixtures, only: [floor_fixture: 0, submit_work_order: 2]

  import MataraWeb.ScriptedWorkbenchProvider,
    only: [offer: 3, workbench: 4]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkerSupervisor
  alias Matara.Revisions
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
    assert_receive {:workbench_provider, _, {:offers, _}}
    pid
  end

  defp work_item(requires \\ %{}) do
    floor = floor_fixture()
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, %{data: [station]}} = Revisions.list_stations(owner, floor.default_revision_id, %{})

    {:ok, _} =
      ByID.update_station(owner, station.id, %{
        "worker" => %{
          "llm" => %{
            "harness" => %{"claude-code" => %{"model" => "m"}},
            "workbench" => %{"requires" => requires}
          }
        }
      })

    {:ok, work_order, _} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "supplying_station_id" => station.id,
        "budget_nano" => 100
      })

    to_string(work_order.root_work_item_id)
  end

  defp open_blockers(id) do
    WorkSubscribers.run(WorkSubscribers.all())
    Work.get_work_item!(WorkerScope.scope(id), id).blockers
  end

  test "a Work Item waits for an offer, says why, and is placed when one appears", ctx do
    id = work_item(%{"gpu" => "nvidia"})
    Execution.ensure_work_item(id)
    Dispatcher.settle()

    assert {:ok, "no Workbench Provider offers a Workbench"} = Execution.explain_wait(@owner, id)

    pid = connect(ctx, [offer("plain", %{}, 1)])
    Dispatcher.settle()
    assert {:ok, "no offer carries gpu=nvidia"} = Execution.explain_wait(@owner, id)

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
    id = work_item()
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
    id = work_item()
    connect(ctx, [offer("a", %{}, 1)])
    Execution.ensure_work_item(id)

    assert_receive {:from_matara, "workbench/destroy", _}, 2_000
    Process.sleep(100)
    assert [%{reason: "workbench_failed"}] = open_blockers(id)
  end

  test "an agent that cannot be started destroys the Workbench and raises a Blocker", ctx do
    id = work_item()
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
    first = work_item()
    second = work_item()
    connect(ctx, [offer("a", %{}, 1)])

    Execution.ensure_work_item(first)
    assert_receive {:from_matara, "workbench/create", _}
    Execution.ensure_work_item(second)
    Dispatcher.settle()

    assert {:ok, "every offer that carries the required labels is full"} =
             Execution.explain_wait(@owner, second)
  end
end
