defmodule Matara.Execution.NoAnswerTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog
  import Matara.ExecutionFixtures

  alias Matara.Execution
  alias Matara.Execution.LlmWorker
  alias MataraWeb.ScriptedWorkbenchProvider

  setup tags do
    setup_execution(timings: Map.get(tags, :timings, []))
  end

  @tag timings: [create: 50]
  test "a provider silent on workbench/create is asked three times, then the Work Item is blocked",
       ctx do
    id = work_item(ctx.provider)

    {_agent, _provider} =
      start_agent(ctx, script: %{"workbench/create" => :no_answer})

    Execution.ensure_work_item(id, ctx.options)

    for _ <- 1..3, do: assert_receive({:from_matara, "workbench/create", _})
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}
    assert [%{reason: "workbench_failed"}] = blockers(ctx, id)
  end

  @tag timings: [start_agent: 50]
  test "a provider silent on agent/start is asked again and never blocked on", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, script: %{"agent/start" => :no_answer})
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(ctx, provider)

    log =
      capture_log(fn ->
        for _ <- 1..5, do: assert_receive({:from_matara, "agent/start", _})
        stop_supervised!(ctx.options.supervisor)
      end)

    assert log =~ "did not answer start_agent for #{wb}; asking again"
    refute_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    assert [] = blockers(ctx, id)
  end

  @tag timings: [ready_after: 300]
  test "a Work Item cancelled while its Workbench is not ready is closed", ctx do
    id = work_item(ctx.provider)

    {_agent, provider} = start_agent(ctx, script: %{"workbench/create" => {:hold, "create"}})
    Execution.ensure_work_item(id, ctx.options)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}
    worker = Process.monitor(LlmWorker.whereis(ctx.options, id))
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all(ctx.options))
    member = Matara.Accounts.scope_for_user(Matara.AcceptanceFixtures.user(:member))
    Matara.WorkFixtures.cancel_work_item(member, id, %{})
    ScriptedWorkbenchProvider.reply(provider, "create", {:ok, %{}})

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    assert_receive {:DOWN, ^worker, :process, _, :normal}
    assert [] = blockers(ctx, id)
  end
end
