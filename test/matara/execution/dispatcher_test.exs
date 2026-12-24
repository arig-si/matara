defmodule Matara.Execution.DispatcherTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.LlmWorker
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkItemWakeups
  alias Matara.Extensions
  alias Matara.Ids
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views.WorkItem
  alias Matara.WorkFixtures
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedExtension

  @owner %Scope{kind: :user, role: :owner}

  setup do
    setup_execution()
  end

  test "a Work Item that is not projected yet is placed once it is", ctx do
    id = work_item(ctx.provider, %{}, %{"model" => "m"}, project: false)
    {_agent, _provider} = start_agent(ctx, [])
    start_supervised!({WorkItemWakeups, ctx.options})

    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)
    refute_received {:from_matara, "workbench/create", _}

    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => _}}, 1_000
  end

  test "no Work Item starts while the Extensions are not healthy", ctx do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {_agent, _provider} = start_agent(ctx, [])
    Extensions.subscribe_to_faults(ctx.options.extensions)
    url = ScriptedExtension.start!()

    {:ok, _} = Extensions.register(owner, "com.example.clone", %{"websocket_url" => url})

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)

    assert {:ok, "Extensions are not healthy"} =
             Execution.explain_wait(@owner, id, ctx.options)

    refute_received {:from_matara, "workbench/create", _}
    assert Work.get_work_item!(owner, id).blockers == []

    ScriptedExtension.answer_initialize(socket, request)

    assert_receive {:extension_faults, []}, 2_000
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => _}}, 1_000
  end

  test "a Work Item is placed again once its Blocker is projected as cleared", ctx do
    id = work_item(ctx.provider)
    :ok = WorkerScope.assign(id)
    :ok = WorkerScope.raise_blocker(id, "agent_failed", "boom")
    assert [%{id: blocker_id}] = blockers(id)
    {_agent, _provider} = start_agent(ctx, [])
    start_supervised!({WorkItemWakeups, ctx.options})

    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, _, _} = Work.clear_blocker(owner, id, to_string(blocker_id), %{})

    blockers = Projections.Blockers.projection()

    WorkSubscribers.all()
    |> Enum.reject(&(&1.name == blockers.name))
    |> WorkSubscribers.run()

    Dispatcher.settle(ctx.options)
    refute_received {:from_matara, "workbench/create", _}

    :ok = EventStore.run_in_sandbox(blockers)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => _}}, 1_000
  end

  test "a running Work Item nobody woke the Dispatcher for is placed by its next resync", ctx do
    id = work_item(ctx.provider)
    {_agent, _provider} = start_agent(ctx, [])
    Dispatcher.settle(ctx.options)
    assert Registry.count(ctx.options.registry) == 0
    refute_received {:from_matara, "workbench/create", _}

    send(ctx.options.dispatcher, :tick)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => _}}, 1_000
    assert {:ok, %{work_item_id: placed}} = Execution.fetch_workbench_for_work_item(@owner, id)
    assert to_string(placed) == id
  end

  test "a Workbench recorded for a Work Item that ended while Matara was down is destroyed",
       ctx do
    id = work_item(ctx.provider)

    Matara.ExecutionEvents.watch([:workbench_cleanup, :stop], %{
      provider_id: to_string(ctx.provider.id)
    })

    Matara.ExecutionEvents.watch([:workbench, :destroyed], %{work_item_id: id})
    wb = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})

    Supervisor.terminate_child(ctx.options.supervisor, Dispatcher)

    {_agent, _provider} = start_agent(ctx, [])
    Supervisor.restart_child(ctx.options.supervisor, Dispatcher)

    wb = to_string(wb)
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 1_000

    assert_receive {:telemetry, [:workbench, :destroyed], %{lifetime: _},
                    %{by: :workbench_cleanup}}

    assert_receive {:telemetry, [:workbench_cleanup, :stop], _, %{destroyed: 1}}, 3_000
    assert {:ok, []} = Execution.list_workbenches(@owner)
  end

  test "a Work Item that ends after a restart, with the provider connected, has its Workbench destroyed",
       ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)
    assert_receive {:prompt, _}
    assert {:ok, %{state: :attached}} = LlmWorker.status(ctx.options, id)

    Supervisor.terminate_child(ctx.options.supervisor, Dispatcher)

    shutdown_workers(ctx.options)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})

    Supervisor.restart_child(ctx.options.supervisor, Dispatcher)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 1_000
    assert {:ok, []} = Execution.list_workbenches(@owner)
  end

  test "a hold of a cleanup task that is killed is dropped", ctx do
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

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})

    {_agent, _provider} = start_agent(ctx, script: %{"workbench/destroy" => {:hold, "destroy"}})

    wb = to_string(wb)
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert %{^id => task} = :sys.get_state(ctx.options.dispatcher).releasing

    down = Process.monitor(task)
    Process.exit(task, :kill)
    assert_receive {:DOWN, ^down, :process, ^task, :killed}
    Dispatcher.settle(ctx.options)

    assert :sys.get_state(ctx.options.dispatcher).releasing == %{}
  end

  test "explain_wait answers while the Dispatcher is busy", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)

    :sys.suspend(ctx.options.dispatcher)

    try do
      assert {:ok, "no Workbench Provider offers a Workbench"} =
               Execution.explain_wait(@owner, id, ctx.options)
    after
      :sys.resume(ctx.options.dispatcher)
    end
  end

  test "a Work Item that is asked about again keeps one retry timer", ctx do
    id = work_item(ctx.provider)
    Repo.update_all(where(WorkItem, id: ^id), set: [station_id: Ecto.UUID.generate()])

    for _ask <- 1..5, do: Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)

    assert %{^id => timer} = :sys.get_state(ctx.options.dispatcher).timers
    assert is_reference(timer)
    assert map_size(:sys.get_state(ctx.options.dispatcher).timers) == 1
  end

  test "a provider whose offers are not known yet is told apart from one with none", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)

    MataraWeb.ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token,
      script: %{
        "offers/list" => fn _ ->
          Process.sleep(400)
          {:ok, %{"offers" => []}}
        end
      }
    )

    assert_receive {:workbench_provider, _, :connected}

    assert eventually(fn ->
             match?({:ok, "no Workbench Provider offers" <> _}, reason(ctx, id))
           end)

    assert {:ok, reason} = reason(ctx, id)
    assert reason =~ "has not reported its offers yet"

    assert eventually(fn ->
             reason(ctx, id) == {:ok, "no Workbench Provider offers a Workbench"}
           end)
  end

  defp reason(ctx, id) do
    Dispatcher.settle(ctx.options)
    Execution.explain_wait(@owner, id, ctx.options)
  end

  defp eventually(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually(fun, tries - 1)
    end
  end
end
