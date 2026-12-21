defmodule Matara.Execution.DispatcherTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerSupervisor
  alias Matara.Ids
  alias Matara.Work.Projections
  alias Matara.WorkFixtures

  @owner %Scope{kind: :user, role: :owner}

  setup do
    setup_execution()
  end

  test "a Work Item that is not projected yet is placed once it is", ctx do
    id = work_item(ctx.provider, %{}, %{"model" => "m"}, project: false)
    {_agent, _provider} = start_agent(ctx, [])

    Execution.ensure_work_item(id)
    Dispatcher.settle()
    assert {:ok, "the Work Item is not readable yet"} = Execution.explain_wait(@owner, id)

    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => _}}, 1_000
    assert {:error, :not_found} = Execution.explain_wait(@owner, id)
  end

  test "a running Work Item nobody woke the Dispatcher for is placed by its next sweep", ctx do
    id = work_item(ctx.provider)
    {_agent, _provider} = start_agent(ctx, [])
    Dispatcher.settle()
    refute_receive {:from_matara, "workbench/create", _}, 100

    send(Dispatcher, :tick)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => _}}, 1_000
    assert {:ok, %{work_item_id: placed}} = Execution.fetch_workbench_for_work_item(@owner, id)
    assert to_string(placed) == id
  end

  test "a Workbench recorded for a Work Item that ended while Matara was down is destroyed",
       ctx do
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

    stop_supervised!(Dispatcher)

    {_agent, _provider} = start_agent(ctx, [])
    start_supervised!(Dispatcher)

    wb = to_string(wb)
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    Process.sleep(100)
    assert {:ok, []} = Execution.list_workbenches(@owner)
  end

  test "a Work Item that ends after a restart, with the provider connected, has its Workbench destroyed",
       ctx do
    id = work_item(ctx.provider)
    {_agent, _provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}

    stop_supervised!(Dispatcher)

    for supervisor <- [WorkerSupervisor, Matara.Execution.ConversationSupervisor],
        {_, pid, _, _} <- DynamicSupervisor.which_children(supervisor),
        do: DynamicSupervisor.terminate_child(supervisor, pid)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})

    start_supervised!(Dispatcher)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    Process.sleep(100)
    assert {:ok, []} = Execution.list_workbenches(@owner)
  end

  test "explain_wait answers while the Dispatcher is busy", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id)
    Dispatcher.settle()

    :sys.suspend(Dispatcher)

    try do
      assert {:ok, "no Workbench Provider offers a Workbench"} =
               Execution.explain_wait(@owner, id)
    after
      :sys.resume(Dispatcher)
    end
  end

  test "a Work Item that is asked about again keeps one retry timer", ctx do
    id = work_item(ctx.provider, %{}, %{"model" => "m"}, project: false)

    for _ask <- 1..5, do: Execution.ensure_work_item(id)
    Dispatcher.settle()

    assert %{^id => timer} = :sys.get_state(Dispatcher).timers
    assert is_reference(timer)
    assert map_size(:sys.get_state(Dispatcher).timers) == 1
  end

  test "a provider whose offers are not known yet is told apart from one with none", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id)

    MataraWeb.ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token,
      script: %{
        "offers/list" => fn _ ->
          Process.sleep(400)
          {:ok, %{"offers" => []}}
        end
      }
    )

    assert_receive {:workbench_provider, _, :connected}
    Dispatcher.settle()

    assert {:ok, reason} = Execution.explain_wait(@owner, id)
    assert reason =~ "has not reported its offers yet"

    assert_receive {:workbench_provider, _, {:offers, []}}, 2_000
    Dispatcher.settle()

    assert {:ok, "no Workbench Provider offers a Workbench"} =
             Execution.explain_wait(@owner, id)
  end
end
