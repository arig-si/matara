defmodule Matara.Execution.NoAnswerTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog
  import Matara.ExecutionFixtures

  alias Matara.Execution
  alias Matara.Execution.Events.SessionClosed

  setup do
    setup_execution(timings: [create: 50, destroy: 50, start_agent: 50])
  end

  test "a provider silent on workbench/create is asked three times, then the session is closed",
       ctx do
    id = session(ctx.provider)

    {_agent, _provider} =
      start_agent(ctx, script: %{"workbench/create" => :no_answer})

    for _ <- 1..3, do: assert_receive({:from_matara, "workbench/create", _}, 2_000)
    assert_receive {:execution_session, ^id, %SessionClosed{}}, 3_000
    assert {"workbench_failed", _detail} = failure(id)
  end

  test "a provider silent on agent/start is asked again and never blocked on", ctx do
    id = session(ctx.provider)
    {_agent, provider} = start_agent(ctx, script: %{"agent/start" => :no_answer})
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
    assert failure(id) == nil
  end

  test "a session closed while its Workbench is not ready starts no agent", ctx do
    id = session(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}, 2_000
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())
    Execution.close_session(id)
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())

    MataraWeb.ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
      "workbench" => MataraWeb.ScriptedWorkbenchProvider.workbench(wb, "general", "ready", "ref")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    refute_received {:from_matara, "agent/start", _}
    assert failure(id) == nil
  end
end
