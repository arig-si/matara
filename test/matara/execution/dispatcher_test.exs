defmodule Matara.Execution.DispatcherTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkbenchLifecycle
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkItemWakeups
  alias Matara.Extensions
  alias Matara.Ids
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.WorkFixtures
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedExtension
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  setup do
    setup_execution()
  end

  defp record(provider, id) do
    wb = Ids.new_workbench_id()
    :ok = WorkerScope.assign(id)

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: provider.id,
        offer: "general",
        state: :ready
      )

    to_string(wb)
  end

  defp lists(wb), do: {:ok, %{"workbenches" => [workbench(wb, "general", "ready", "r")]}}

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

    {:ok, _} =
      Extensions.register(owner, "com.example.clone", %{
        "title" => "Clone",
        "websocket_url" => url
      })

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)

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

  test "a Workbench with no process whose Work Item ended is destroyed by its lifecycle", ctx do
    id = work_item(ctx.provider)
    wb = record(ctx.provider, id)
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})

    Matara.ExecutionEvents.watch([:workbench, :destroyed], %{work_item_id: id})
    {_agent, _provider} = start_agent(ctx, script: %{"workbench/list" => lists(wb)})

    Dispatcher.resync(ctx.options)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 1_000
    assert_receive {:telemetry, [:workbench, :destroyed], %{lifetime: _}, _}
    refute_received {:from_matara, "agent/start", _}
    refute_received {:from_matara, "agent/attach", _}
    assert {:ok, []} = Execution.list_workbenches(@owner)
  end

  test "a Work Item that ended in the inbox only is not rejoined", ctx do
    id = work_item(ctx.provider)
    wb = record(ctx.provider, id)
    WorkSubscribers.run(WorkSubscribers.all())
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = Work.cancel_work_item(member, id, %{})
    :ok = EventStore.run_in_sandbox(Projections.Inbox.projection())

    {_agent, _provider} = start_agent(ctx, script: %{"workbench/list" => lists(wb)})
    Dispatcher.resync(ctx.options)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 1_000
    refute_received {:from_matara, "agent/start", _}
    refute_received {:from_matara, "agent/attach", _}
    assert {:ok, item} = Work.fetch_work_item(id)
    refute Work.work_item_ended?(item)
  end

  test "a Workbench with no process whose Work Item is blocked is destroyed, not rejoined", ctx do
    id = work_item(ctx.provider)
    wb = record(ctx.provider, id)
    :ok = WorkerScope.raise_blocker(id, "agent_failed", "boom")
    assert [_blocker] = blockers(id)

    {_agent, _provider} = start_agent(ctx, script: %{"workbench/list" => lists(wb)})
    Dispatcher.resync(ctx.options)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 1_000
    refute_received {:from_matara, "agent/start", _}
    refute_received {:from_matara, "agent/attach", _}
    assert [_still_one] = blockers(id)
  end

  test "a Work Item that ends after a restart, with the provider connected, has its Workbench destroyed",
       ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)
    assert_receive {:prompt, _}
    assert {:ok, %{state: :attached}} = WorkbenchLifecycle.status(ctx.options, id)

    ScriptedWorkbenchProvider.script(provider, "workbench/list", lists(wb))
    shutdown_dispatcher(ctx.options)

    shutdown_workers(ctx.options)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})

    Supervisor.restart_child(ctx.options.supervisor, Dispatcher)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 1_000
    assert {:ok, []} = Execution.list_workbenches(@owner)
  end
end
