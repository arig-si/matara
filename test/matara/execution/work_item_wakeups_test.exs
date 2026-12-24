defmodule Matara.Execution.WorkItemWakeupsTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.LlmWorker
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkItemWakeups
  alias Matara.Work
  alias Matara.Work.Projections

  defp settle_wakeups(options) do
    [pid] =
      for {WorkItemWakeups, pid, _, _} <- Supervisor.which_children(options.supervisor), do: pid

    :sys.get_state(pid)
    Dispatcher.settle(options)
  end

  setup tags do
    setup_execution(wakeups?: true, timings: Map.get(tags, :timings, []))
  end

  test "a cleared Blocker places the Work Item when the Work Item view catches up", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, capabilities: %{})
    Execution.ensure_work_item(id, ctx.options)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => first}}
    worker = Process.monitor(LlmWorker.whereis(ctx.options, id))
    make_ready(ctx, provider, first)
    await_blocker(id)
    assert_receive {:DOWN, ^worker, _, _, _}
    [blocker] = blockers(ctx, id)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = Work.clear_blocker(member, id, to_string(blocker.id), %{})
    refute_receive {:from_matara, "workbench/create", _}, 200
    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => second}}, 1_000
    assert second != first
  end

  test "a changed Work Item with a new Blocker gets no Worker before the Blockers view runs",
       ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    make_ready(ctx, provider)
    assert_receive {:prompt, _}
    settle_wakeups(ctx.options)
    shutdown_workers(ctx.options)
    :ok = WorkerScope.raise_blocker(id, "needs_access", "No access")
    drain(id)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = Work.act(member, id, "change_budget", %{"delta_nano" => 5})
    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())

    refute_receive {:execution_work_item, ^id, {:worker_started, _}}, 500
    assert LlmWorker.whereis(ctx.options, id) == nil
  end

  @tag timings: [resync: 300]
  test "what changed while WorkItemWakeups was down is placed by the next resync", ctx do
    {_agent, _provider} = start_agent(ctx, [])
    Dispatcher.settle(ctx.options)
    :ok = Supervisor.terminate_child(ctx.options.supervisor, WorkItemWakeups)
    work_item(ctx.provider)
    {:ok, _} = Supervisor.restart_child(ctx.options.supervisor, WorkItemWakeups)

    assert_receive {:from_matara, "workbench/create", _}, 1_000
  end

  test "what changed while the Dispatcher was down is placed when it starts again", ctx do
    {_agent, _provider} = start_agent(ctx, [])
    Dispatcher.settle(ctx.options)
    :ok = Supervisor.terminate_child(ctx.options.supervisor, Dispatcher)
    work_item(ctx.provider)
    refute_receive {:from_matara, "workbench/create", _}, 200
    {:ok, _} = Supervisor.restart_child(ctx.options.supervisor, Dispatcher)

    assert_receive {:from_matara, "workbench/create", _}, 1_000
  end
end
