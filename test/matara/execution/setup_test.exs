defmodule Matara.Execution.SetupTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.WorkbenchLifecycle
  alias Matara.Work
  alias MataraWeb.ScriptedWorkbenchProvider

  @script "apt-get install -y ripgrep\n"

  setup do
    setup_execution(wakeups?: true)
  end

  defp ready(provider, wb),
    do:
      ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
        "workbench" => ScriptedWorkbenchProvider.workbench(wb, "general", "ready", "r")
      })

  defp place(ctx, opts \\ [], agent_opts \\ []) do
    id = work_item(ctx.provider, %{}, %{"model" => "m"}, Keyword.put_new(opts, :setup, @script))
    {agent, provider} = start_agent(ctx, agent_opts)
    Execution.ensure_work_item(id, ctx.options)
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

  test "the Station's script runs in the Workbench before the agent starts", ctx do
    run = place(ctx, [floor_name: "Story Room"], exec({:hold, "setup"}))
    %{id: id, wb: wb} = run

    assert_receive {:from_matara, "workbench/exec", %{"stdin" => @script} = params}

    assert %{
             "workbenchId" => ^wb,
             "command" => ["sh", "-s"],
             "stdin" => @script,
             "timeoutMs" => 3_600_000,
             "env" => env
           } = params

    assert env == %{
             "MATARA_WORK_ITEM_ID" => id,
             "MATARA_FLOOR" => "Story Room",
             "MATARA_REVISION" => "1",
             "MATARA_STATION" => "lead"
           }

    refute_receive {:from_matara, "agent/start", _}, 100

    ScriptedWorkbenchProvider.reply(run.provider, "setup", exit_with(0, ""))
    assert_receive {:from_matara, "agent/start", _}
  end

  test "a Station with no script only has git configured", ctx do
    place(ctx, setup: nil)
    url = MataraWeb.Endpoint.url()

    assert_receive {:from_matara, "agent/start", _}
    assert_received {:from_matara, "workbench/exec", %{"env" => %{"PUBLIC_URL" => ^url}}}
    refute_received {:from_matara, "workbench/exec", _}
  end

  test "a failed script blocks the Work Item and resuming sets up a new Workbench", ctx do
    %{id: id, wb: wb, provider: provider} =
      place(ctx, [], exec(exit_with(1, "reading\nE: Unable to locate package\n")))

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000
    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    refute_received {:from_matara, "agent/start", _}

    assert [blocker] = blockers(id)
    assert blocker.reason == "setup_failed"

    assert blocker.detail ==
             "Setup failed at the Station's setup script: reading\nE: Unable to locate package"

    drain(id)
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, _, _} = Work.clear_blocker(owner, id, to_string(blocker.id), %{})
    assert blockers(id) == []

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 3_000
    assert new != wb

    ready(provider, new)

    assert_receive {:from_matara, "workbench/exec", %{"workbenchId" => ^new, "stdin" => @script}},
                   3_000
  end

  test "a script that times out blocks the Work Item", ctx do
    %{id: id, wb: wb} = place(ctx, [], exec({:error, -32_007, "Command timed out"}))

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000

    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}

    assert [%{detail: "Setup failed at the Station's setup script: Command timed out"}] =
             blockers(id)
  end

  test "a provider that disconnects during Setup gets a new Workbench and no Blocker", ctx do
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
    assert blockers(run.id) == []
  end

  test "a Setup that was cut off by a restart is not run again in the same Workbench", ctx do
    run = place(ctx, [], exec({:hold, "setup"}))
    wb = run.wb
    assert_receive {:from_matara, "workbench/exec", %{"stdin" => @script}}

    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", listing(wb))
    crash(WorkbenchLifecycle.whereis(ctx.options, run.id), run.id)

    new = assert_new_workbench(wb)
    ready(run.provider, new)

    assert_receive {:from_matara, "workbench/exec", %{"workbenchId" => ^new, "stdin" => @script}},
                   3_000

    refute_received {:from_matara, "workbench/exec", %{"workbenchId" => ^wb, "stdin" => @script}}
    assert blockers(run.id) == []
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
    crash(WorkbenchLifecycle.whereis(ctx.options, run.id), run.id)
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
      WorkbenchLifecycle.whereis(ctx.options, run.id),
      {:workbench_provider, ctx.provider.id, :connected}
    )

    assert_receive {:from_matara, "agent/start", %{"workbenchId" => ^wb}}, 3_000
    refute_received {:from_matara, "workbench/exec", _}
    refute_received {:from_matara, "workbench/destroy", _}
  end

  test "a Work Item whose Station cannot be read is blocked instead of set up", ctx do
    _synced = :sys.get_state(ctx.options.extensions)

    data = %WorkbenchLifecycle.Data{
      options: ctx.options,
      timesheet: nil,
      work_item_id: to_string(Matara.Ids.new_work_item_id()),
      workbench_id: to_string(Matara.Ids.new_workbench_id()),
      provider_id: nil,
      offer: "general",
      harness: "claude-code",
      settings: %{},
      session: %Matara.Execution.Session{system: "prompt"},
      subscribed?: true,
      delay: 1
    }

    assert {:next_state, :closing, %{action: {:blocker, "setup_failed", _}}, []} =
             WorkbenchLifecycle.handle_event(:state_timeout, :go, :preparing, data)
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
