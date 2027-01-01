defmodule Matara.Execution.WorkbenchLifecycleTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.WorkbenchLifecycle
  alias Matara.Execution.WorkerScope
  alias Matara.Work
  alias Matara.WorkSubscribers

  setup ctx do
    setup_execution(timings: [poll: ctx.poll])
  end

  defp stopped_agent(ctx) do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, background: [])
    Execution.ensure_work_item(id, ctx.options)
    make_ready(provider)
    assert_receive {:prompt, [%{"text" => "You are the Station Worker" <> _rest}]}
    await_turn_end(id)
    id
  end

  @tag poll: 300
  test "nudges once for a move, and again after something arrived in the inbox", ctx do
    id = stopped_agent(ctx)
    refute_receive {:prompt, _}, 150
    assert_receive {:prompt, [%{"text" => nudge}]}, 2_000
    assert nudge =~ "still in handoff"
    refute_receive {:prompt, _}, 1_000

    worker = WorkerScope.scope(id)
    {:ok, _, _} = commit_work_item(worker, id, %{"understanding" => "Do it."})
    WorkSubscribers.run(WorkSubscribers.all())
    assert_receive {:prompt, [%{"text" => nudge}]}, 2_000
    assert nudge =~ "`return_result` was not called"
    refute_receive {:prompt, _}, 1_000

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = change_budget(member, id, %{"delta_nano" => 1_000})
    WorkSubscribers.run(WorkSubscribers.all())
    {:ok, _inbox} = Work.read_inbox(worker, id)
    assert_receive {:prompt, [%{"text" => "Your turn ended" <> _rest}]}, 2_000
  end

  @tag poll: 60_000
  test "does not nudge on two decisions less than a poll apart", ctx do
    id = stopped_agent(ctx)
    lifecycle = WorkbenchLifecycle.whereis(ctx.options, id)
    send(lifecycle, {:work_item_inbox, id})
    send(lifecycle, {:work_item_inbox, id})
    assert {:ok, %{last_turn: :finished}} = WorkbenchLifecycle.status(ctx.options, id)
    refute_receive {:prompt, _}, 200
  end
end
