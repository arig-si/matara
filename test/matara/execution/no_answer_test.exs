defmodule Matara.Execution.NoAnswerTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog
  import Matara.ExecutionFixtures

  alias Matara.Execution

  setup do
    setup_execution(timings: [create: 50, destroy: 50, start_agent: 50])
  end

  test "a provider silent on workbench/create is asked three times, then the Work Item is blocked",
       ctx do
    id = work_item(ctx.provider)

    {_agent, _provider} =
      start_agent(ctx, script: %{"workbench/create" => :no_answer})

    Execution.ensure_work_item(id, ctx.options)

    for _ <- 1..3, do: assert_receive({:from_matara, "workbench/create", _}, 2_000)
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000
    assert [%{reason: "workbench_failed"}] = blockers(id)
  end

  test "a provider silent on agent/start is asked again and never blocked on", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, script: %{"agent/start" => :no_answer})
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)

    log =
      capture_log(fn ->
        for _ <- 1..5, do: assert_receive({:from_matara, "agent/start", _}, 2_000)
        shutdown_dispatcher(ctx.options)
        shutdown_workers(ctx.options)
        stop_supervised!(ctx.options.supervisor)
      end)

    assert log =~ "did not answer start_agent for #{wb}; asking again"
    refute_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    assert [] = blockers(id)
  end

  test "a Work Item cancelled while its Workbench is not ready is closed", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}, 2_000
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())
    member = Matara.Accounts.scope_for_user(Matara.AcceptanceFixtures.user(:member))
    Matara.WorkFixtures.cancel_work_item(member, id, %{})
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())

    MataraWeb.ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
      "workbench" => MataraWeb.ScriptedWorkbenchProvider.workbench(wb, "general", "ready", "ref")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    refute_received {:from_matara, "agent/start", _}
    assert [] = blockers(id)
  end
end
