defmodule Matara.Execution.TimekeepingTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog
  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Timekeeping
  alias Matara.Execution.Workbenches
  alias Matara.Timesheets
  alias Matara.Timesheets.Timesheet
  alias Matara.Work.Views.WorkOrder
  alias Matara.WorkFixtures
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  setup do
    setup_execution()
  end

  defp lines(id, kind),
    do: Enum.filter(Timesheets.preload(timesheet(id)).lines, &(&1.kind == kind))

  defp in_turn(ctx, opts \\ []) do
    id = work_item(ctx.provider)
    {agent, provider} = start_agent(ctx, [hold: true] ++ opts)
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)
    await_turn_start(id)
    assert [%{ended_at: nil}] = lines(id, :turn)
    script_list(provider, wb)
    %{id: id, agent: agent, provider: provider, wb: wb}
  end

  defp script_list(provider, wb) do
    ScriptedWorkbenchProvider.script(
      provider,
      "workbench/list",
      {:ok, %{"workbenches" => [workbench(wb, "general", "ready", "r")]}}
    )
  end

  defp await_turn_start(id),
    do: assert_receive({:execution_work_item, ^id, {:turn_started, _}}, 5_000)

  defp cancel(id) do
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})
    WorkSubscribers.run(WorkSubscribers.all())
  end

  test "a wait for a Workbench is one line however often the Dispatcher looks, until it is placed",
       ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)
    assert [%{ended_at: nil} = wait] = lines(id, :workbench_wait)
    assert wait.reason == "no Workbench Provider offers a Workbench"

    Timesheets.subscribe_timesheets(@owner, %WorkOrder{id: timesheet(id).work_order_id})
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.resync(ctx.options)
    refute_received {:updated, _}
    assert lines(id, :workbench_wait) == [wait]

    start_agent(ctx, [])
    assert_receive {:from_matara, "workbench/create", _}, 1_000
    waits = lines(id, :workbench_wait)
    assert hd(waits).started_at == wait.started_at
    assert Enum.all?(waits, & &1.ended_at)
  end

  test "a wait ends when the Work Item does", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)
    cancel(id)
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)

    assert [%{ended_at: %DateTime{}}] = lines(id, :workbench_wait)
  end

  test "a wait left open by a Dispatcher that stopped ends once the Work Item is placed", ctx do
    id = work_item(ctx.provider)
    Timekeeping.workbench_wait_started(timesheet(id), "from before")
    start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    assert_receive {:from_matara, "workbench/create", _}, 1_000

    assert [%{reason: "from before", ended_at: %DateTime{}}] = lines(id, :workbench_wait)
  end

  test "a Turn ends when the agent stops", ctx do
    run = in_turn(ctx)
    ScriptedAgent.release(run.agent, :ok)
    await_turn_end(run.id)
    assert [%{ended_at: %DateTime{}} | _] = lines(run.id, :turn)
  end

  test "an agent that works without a prompt gets a Turn of its own", ctx do
    run = in_turn(ctx)
    ScriptedAgent.release(run.agent, :ok)
    await_turn_end(run.id)
    Timesheets.subscribe_timesheets(@owner, %WorkOrder{id: timesheet(run.id).work_order_id})

    ScriptedAgent.report(run.agent, %{state: "running"})
    assert_receive {:updated, _}, 2_000
    assert [%{ended_at: %DateTime{}}, %{ended_at: nil}] = lines(run.id, :turn)

    ScriptedAgent.report(run.agent, %{state: "idle", stopReason: "end_turn"})
    assert_receive {:updated, _}, 2_000
    assert [_, %{ended_at: %DateTime{}}] = lines(run.id, :turn)
    refute_received {:execution_work_item, _, {:turn_started, _}}
  end

  test "a Turn ends when its Work Item does", ctx do
    run = in_turn(ctx)
    cancel(run.id)
    assert_receive {:execution_work_item, _, {:workbench_destroyed, _}}, 3_000
    assert [%{ended_at: %DateTime{}}] = lines(run.id, :turn)
  end

  test "a Turn stays open while Matara restarts", ctx do
    run = in_turn(ctx)
    [turn] = lines(run.id, :turn)

    shutdown_dispatcher(ctx.options)
    shutdown_workers(ctx.options)
    Supervisor.restart_child(ctx.options.supervisor, Dispatcher)
    Dispatcher.resync(ctx.options)
    await_rejoined(run.id)

    assert lines(run.id, :turn) == [turn]
  end

  test "a Turn ends when its agent is started again, and the next prompt is a new one", ctx do
    run = in_turn(ctx)
    GenServer.stop(run.provider)
    assert_receive {:workbench_provider, _, :disconnected}

    attach = fn
      %{"lastReceived" => 0} -> {:ok, %{"lastReceived" => 0}}
      _params -> {:error, -32_006, "Messages gone"}
    end

    provider = connect_agent(ctx, run.agent, attach: attach)
    script_list(provider, run.wb)
    await_turn_start(run.id)

    assert [%{ended_at: %DateTime{}}, %{ended_at: nil}] = lines(run.id, :turn)
  end

  test "a Turn without an LLM Worker ends when the record of its Workbench is deleted", ctx do
    run = in_turn(ctx)
    shutdown_dispatcher(ctx.options)
    shutdown_workers(ctx.options)

    Workbenches.delete(run.wb, ctx.options.extensions)

    assert [%{ended_at: %DateTime{}}] = lines(run.id, :turn)
  end

  test "a Turn left open ends when its Workbench is closed before it is prepared again", ctx do
    run = in_turn(ctx)
    shutdown_dispatcher(ctx.options)
    shutdown_workers(ctx.options)

    ScriptedWorkbenchProvider.script(
      run.provider,
      "workbench/list",
      {:ok, %{"workbenches" => [workbench(run.wb, "general", "failed", "r")]}}
    )

    Supervisor.restart_child(ctx.options.supervisor, Dispatcher)
    Dispatcher.resync(ctx.options)
    id = run.id
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 5_000

    assert [%{ended_at: %DateTime{}}] = lines(id, :turn)
  end

  test "a line that cannot be written is logged" do
    assert capture_log(fn ->
             Timekeeping.turn_started(%Timesheet{id: Ecto.UUID.generate(), work_item_id: "no-id"})
           end) =~
             "Could not write the Timesheet of no-id"
  end
end
