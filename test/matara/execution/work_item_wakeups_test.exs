defmodule Matara.Execution.WorkItemWakeupsTest do
  use Matara.DataCase, async: false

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

  defp wakeups(options) do
    [pid] =
      for {WorkItemWakeups, pid, _, _} <- Supervisor.which_children(options.supervisor), do: pid

    pid
  end

  defp handle_announcements(options), do: :sys.get_state(wakeups(options))

  setup do
    setup_execution(wakeups?: true)
  end

  test "a cleared Blocker places the Work Item when the Work Item view catches up", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, capabilities: %{})
    Execution.ensure_work_item(id, ctx.options)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => first}}
    worker = Process.monitor(LlmWorker.whereis(ctx.options, id))
    make_ready(provider, first)
    await_blocker(id)
    assert_receive {:DOWN, ^worker, _, _, _}
    [blocker] = blockers(id)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = Work.clear_blocker(member, id, to_string(blocker.id), %{})
    refute_receive {:from_matara, "workbench/create", _}, 200
    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => second}}, 1_000
    assert second != first
  end

  test "a woken Work Item with a new Blocker gets no Worker before the Blockers view runs", ctx do
    {_agent, _provider} = start_agent(ctx, [])
    Dispatcher.settle(ctx.options)
    :sys.suspend(ctx.options.dispatcher)
    id = work_item(ctx.provider)
    :ok = WorkerScope.assign(id)
    :ok = WorkerScope.raise_blocker(id, "needs_access", "No access")
    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())
    handle_announcements(ctx.options)
    :sys.resume(ctx.options.dispatcher)
    Dispatcher.settle(ctx.options)

    refute_receive {:from_matara, "workbench/create", _}, 500
  end

  test "a new Work Item is placed when it appears in the view", ctx do
    {_agent, _provider} = start_agent(ctx, [])
    Dispatcher.settle(ctx.options)
    work_item(ctx.provider)

    assert_receive {:from_matara, "workbench/create", _}, 1_000
  end

  test "a change to a Work Item with a Worker does not wake the Dispatcher", ctx do
    {_agent, _provider} = start_agent(ctx, [])
    id = work_item(ctx.provider)
    assert_receive {:from_matara, "workbench/create", _}
    handle_announcements(ctx.options)
    Dispatcher.settle(ctx.options)
    :sys.suspend(ctx.options.dispatcher)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = Work.act(member, id, "change_budget", %{"delta_nano" => 5})
    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())
    handle_announcements(ctx.options)

    dispatcher = Process.whereis(ctx.options.dispatcher)
    {:messages, messages} = Process.info(dispatcher, :messages)
    :sys.resume(dispatcher)
    refute {:"$gen_cast", {:ensure, id}} in messages
  end

  test "a wake-up lost with WorkItemWakeups is made up for as soon as it starts again", ctx do
    {_agent, _provider} = start_agent(ctx, [])
    Dispatcher.settle(ctx.options)
    pid = wakeups(ctx.options)
    :sys.suspend(pid)
    work_item(ctx.provider)
    refute_receive {:from_matara, "workbench/create", _}, 200
    Process.exit(pid, :kill)

    assert_receive {:from_matara, "workbench/create", _}, 1_000
  end

  test "resuming after a failed script sets up a new Workbench", ctx do
    id = work_item(ctx.provider, %{}, %{"model" => "m"}, setup: "false\n")
    failed = {:ok, %{"exitCode" => 1, "stdout" => "", "stderr" => "no", "truncated" => false}}
    {_agent, provider} = start_agent(ctx, script: %{"workbench/exec" => failed})
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)
    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000
    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    [blocker] = blockers(id)
    drain(id)

    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, _, _} = Work.clear_blocker(owner, id, to_string(blocker.id), %{})
    assert blockers(id) == []

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 3_000
    assert new != wb
    make_ready(provider, new)
    assert_receive {:from_matara, "workbench/exec", %{"workbenchId" => ^new}}, 3_000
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
