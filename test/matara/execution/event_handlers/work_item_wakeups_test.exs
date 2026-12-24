defmodule Matara.Execution.EventHandlers.WorkItemWakeupsTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Execution
  alias Matara.Execution.EventHandlers.WorkItemWakeups
  alias Matara.Execution.LlmWorker
  alias Matara.Work

  setup do
    setup_execution()
  end

  test "a cleared Blocker places the Work Item before the Blockers projection has run", ctx do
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
    :ok = EventStore.run_in_sandbox(WorkItemWakeups.event_handler(ctx.options))

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => second}}, 1_000
    assert second != first
  end
end
