defmodule Matara.Execution.SetupTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures

  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.SessionServer
  alias MataraWeb.ScriptedWorkbenchProvider

  @script "apt-get install -y ripgrep\n"

  setup do
    setup_execution()
  end

  defp ready(provider, wb),
    do:
      ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
        "workbench" => ScriptedWorkbenchProvider.workbench(wb, "general", "ready", "r")
      })

  defp place(ctx, opts \\ [], agent_opts \\ []) do
    id = session(ctx.provider, %{}, %{"model" => "m"}, Keyword.put_new(opts, :setup, @script))
    {agent, provider} = start_agent(ctx, agent_opts)
    wb = make_ready(provider)
    %{id: id, agent: agent, provider: provider, wb: wb}
  end

  defp exec(reply) do
    [
      script: %{
        "workbench/exec" => fn
          %{"stdin" => @script} -> reply
          _git -> exit_with(0, "")
        end
      }
    ]
  end

  defp exit_with(code, stderr),
    do: {:ok, %{"exitCode" => code, "stdout" => "", "stderr" => stderr, "truncated" => false}}

  defp assert_new_workbench(old) do
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^old}}, 3_000
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 3_000
    assert new != old
    new
  end

  test "the setup script runs in the Workbench before the agent starts", ctx do
    run = place(ctx, [env: %{"MATARA_STATION" => "lead"}], exec({:hold, "setup"}))
    wb = run.wb

    assert_receive {:from_matara, "workbench/exec", %{"stdin" => @script} = params}

    assert %{
             "workbenchId" => ^wb,
             "command" => ["sh", "-s"],
             "stdin" => @script,
             "timeoutMs" => 3_600_000,
             "env" => env
           } = params

    assert env == %{"MATARA_STATION" => "lead"}

    refute_receive {:from_matara, "agent/start", _}, 100

    ScriptedWorkbenchProvider.reply(run.provider, "setup", exit_with(0, ""))
    assert_receive {:from_matara, "agent/start", _}
  end

  test "a session with no script only has git configured", ctx do
    place(ctx, setup: nil)
    url = MataraWeb.Endpoint.url()

    assert_receive {:from_matara, "agent/start", _}
    assert_received {:from_matara, "workbench/exec", %{"env" => %{"PUBLIC_URL" => ^url}}}
    refute_received {:from_matara, "workbench/exec", _}
  end

  test "a failed script closes the session", ctx do
    %{id: id, wb: wb} =
      place(ctx, [], exec(exit_with(1, "reading\nE: Unable to locate package\n")))

    assert_receive {:execution_session, ^id, %SessionClosed{failure_reason: "setup_failed"}},
                   3_000

    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    refute_received {:from_matara, "agent/start", _}

    assert failure(id) ==
             {"setup_failed",
              "Setup failed at the setup script: reading\nE: Unable to locate package"}
  end

  test "a script that times out closes the session", ctx do
    %{id: id, wb: wb} = place(ctx, [], exec({:error, -32_007, "Command timed out"}))

    assert_receive {:execution_session, ^id, %SessionClosed{failure_reason: "setup_failed"}},
                   3_000

    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}

    assert {_reason, "Setup failed at the setup script: Command timed out"} =
             failure(id)
  end

  test "a provider that disconnects during Setup gets a new Workbench", ctx do
    run = place(ctx, [], exec({:hold, "setup"}))
    assert_receive {:from_matara, "workbench/exec", %{"stdin" => @script}}

    old = run.wb
    GenServer.stop(run.provider)
    provider = connect_agent(ctx, run.agent)

    new = assert_new_workbench(old)
    ready(provider, new)

    assert_receive {:from_matara, "workbench/exec", %{"workbenchId" => ^new, "stdin" => @script}},
                   3_000

    assert_receive {:from_matara, "agent/start", %{"workbenchId" => ^new}}, 3_000
    refute_received {:from_matara, "workbench/exec", %{"workbenchId" => ^old, "stdin" => @script}}
    assert failure(run.id) == nil
  end

  test "a Setup that was cut off by a restart is not run again in the same Workbench", ctx do
    run = place(ctx, [], exec({:hold, "setup"}))
    wb = run.wb
    assert_receive {:from_matara, "workbench/exec", %{"stdin" => @script}}

    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", listing(wb))
    crash(SessionServer.whereis(ctx.options, run.id), run.id)

    new = assert_new_workbench(wb)
    ready(run.provider, new)

    assert_receive {:from_matara, "workbench/exec", %{"workbenchId" => ^new, "stdin" => @script}},
                   3_000

    refute_received {:from_matara, "workbench/exec", %{"workbenchId" => ^wb, "stdin" => @script}}
    assert failure(run.id) == nil
  end

  test "a Setup that finished is not run again after a restart", ctx do
    run = place(ctx)
    wb = run.wb
    assert_receive {:from_matara, "workbench/exec", %{"env" => %{"PUBLIC_URL" => _}}}
    assert_receive {:from_matara, "workbench/exec", %{"stdin" => @script}}
    assert_receive {:from_matara, "agent/start", _}
    assert_receive {:from_matara, "agent/attach", _}
    assert_receive {:prompt, _}

    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", listing(wb))
    drain(run.id)
    crash(SessionServer.whereis(ctx.options, run.id), run.id)
    await_replacement(run.id)

    assert_receive {:from_matara, "agent/attach", _}
    refute_received {:from_matara, "workbench/exec", _}
    refute_received {:from_matara, "workbench/destroy", _}
  end

  test "an agent restarted in the same Workbench skips Setup", ctx do
    run = place(ctx)
    wb = run.wb
    assert_receive {:from_matara, "workbench/exec", %{"env" => %{"PUBLIC_URL" => _}}}
    assert_receive {:from_matara, "workbench/exec", %{"stdin" => @script}}
    assert_receive {:from_matara, "agent/start", _}
    assert_receive {:from_matara, "agent/attach", _}
    assert_receive {:prompt, _}

    ScriptedWorkbenchProvider.script(run.provider, "agent/attach", unknown_agent_once())

    send(
      SessionServer.whereis(ctx.options, run.id),
      {:workbench_provider, ctx.provider.id, :connected}
    )

    assert_receive {:from_matara, "agent/start", %{"workbenchId" => ^wb}}, 3_000
    refute_received {:from_matara, "workbench/exec", _}
    refute_received {:from_matara, "workbench/destroy", _}
  end

  defp unknown_agent_once do
    counter = :counters.new(1, [])

    fn _params ->
      :counters.add(counter, 1, 1)

      if :counters.get(counter, 1) == 1,
        do: {:error, -32_005, "Unknown agent"},
        else: :no_answer
    end
  end

  defp listing(wb),
    do:
      {:ok,
       %{"workbenches" => [ScriptedWorkbenchProvider.workbench(wb, "general", "ready", "r")]}}
end
