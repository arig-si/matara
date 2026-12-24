defmodule Matara.Execution.LlmWorkerTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Execution
  alias Matara.Execution.WorkerScope
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  setup do
    setup_execution()
  end

  defp settle(ctx), do: WorkSubscribers.run(WorkSubscribers.all(ctx.options))

  test "a rejected result is taken up when the Work Item view catches up after the Inbox", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    make_ready(ctx, provider)
    assert_receive {:prompt, _}
    await_turn_end(id)

    worker = WorkerScope.scope(id)
    {:ok, _, _} = Work.commit_work_item(worker, id, %{"understanding" => "Ready"})
    settle(ctx)
    {:ok, _, _} = Work.return_work_item(worker, id, %{"result" => "Done"})
    settle(ctx)
    flush()

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = Work.reject_work_item(member, id, %{"reason" => "No"})
    :ok = EventStore.run_in_sandbox(Projections.Inbox.projection())
    refute_receive {:prompt, _}, 200
    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())

    assert_receive {:prompt, _}, 1_000
  end
end
