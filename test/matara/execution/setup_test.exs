defmodule Matara.Execution.SetupTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.LlmWorker
  alias Matara.Work
  alias MataraWeb.ScriptedWorkbenchProvider

  @script "apt-get install -y ripgrep\n"

  setup do
    setup_execution()
  end

  defp place(ctx, opts \\ [], agent_opts \\ []) do
    id = work_item(ctx.provider, %{}, %{"model" => "m"}, Keyword.put_new(opts, :setup, @script))
    {agent, provider} = start_agent(ctx, agent_opts)
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(ctx, provider)
    %{id: id, agent: agent, provider: provider, wb: wb}
  end

  defp exec(reply), do: [script: %{"workbench/exec" => reply}]

  defp exit_with(code, stderr),
    do: {:ok, %{"exitCode" => code, "stdout" => "", "stderr" => stderr, "truncated" => false}}

  defp assert_new_workbench(old) do
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^old}}, 3_000
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 3_000
    assert new != old
    new
  end

  test "the Station's script runs in the Workbench before the agent starts", ctx do
    run = place(ctx, [], exec({:hold, "setup"}))
    %{id: id, wb: wb} = run

    assert_receive {:from_matara, "workbench/exec", params}

    assert %{
             "workbenchId" => ^wb,
             "command" => ["sh", "-s"],
             "stdin" => @script,
             "timeoutMs" => 3_600_000,
             "env" => env
           } = params

    assert %{
             "MATARA_WORK_ITEM_ID" => ^id,
             "MATARA_FLOOR" => floor,
             "MATARA_REVISION" => revision,
             "MATARA_STATION" => station
           } = env

    assert map_size(env) == 4
    assert floor != "" and station != ""
    assert {_number, ""} = Integer.parse(revision)
    refute_receive {:from_matara, "agent/start", _}, 100

    ScriptedWorkbenchProvider.reply(run.provider, "setup", exit_with(0, ""))
    assert_receive {:from_matara, "agent/start", _}
  end

  test "a Station with no script has an empty Setup", ctx do
    place(ctx, setup: nil)

    assert_receive {:from_matara, "agent/start", _}
    refute_received {:from_matara, "workbench/exec", _}
  end

  test "a failed script blocks the Work Item and resuming sets up a new Workbench", ctx do
    %{id: id, wb: wb, provider: provider} =
      place(ctx, [], exec(exit_with(1, "reading\nE: Unable to locate package\n")))

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000
    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    refute_received {:from_matara, "agent/start", _}

    assert [blocker] = blockers(ctx, id)
    assert blocker.reason == "setup_failed"

    assert blocker.detail ==
             "Setup failed at the Station's setup script: reading\nE: Unable to locate package"

    drain(id)
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, _, _} = Work.clear_blocker(owner, id, to_string(blocker.id), %{})
    assert blockers(ctx, id) == []

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 3_000
    assert new != wb

    ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
      "workbench" => ScriptedWorkbenchProvider.workbench(new, "general", "ready", "r")
    })

    assert_receive {:from_matara, "workbench/exec", %{"workbenchId" => ^new}}, 3_000
  end

  test "a script that times out blocks the Work Item", ctx do
    %{id: id} = place(ctx, [], exec({:error, -32_007, "Command timed out"}))

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000

    assert [%{detail: "Setup failed at the Station's setup script: Command timed out"}] =
             blockers(ctx, id)
  end

  test "a provider that disconnects during Setup gets a new Workbench and no Blocker", ctx do
    run = place(ctx, [], exec({:hold, "setup"}))
    assert_receive {:from_matara, "workbench/exec", _}

    GenServer.stop(run.provider)
    connect_agent(ctx, run.agent)

    assert_new_workbench(run.wb)
    refute_received {:from_matara, "workbench/exec", _}
    assert blockers(ctx, run.id) == []
  end

  test "a Setup that was cut off by a restart is not run again in the same Workbench", ctx do
    run = place(ctx, [], exec({:hold, "setup"}))
    wb = run.wb
    assert_receive {:from_matara, "workbench/exec", _}

    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", listing(wb))
    crash(LlmWorker.whereis(ctx.options, run.id), run.id)

    assert_new_workbench(wb)
    refute_received {:from_matara, "workbench/exec", %{"workbenchId" => ^wb}}
    assert blockers(ctx, run.id) == []
  end

  test "a Setup that finished is not run again after a restart", ctx do
    run = place(ctx)
    wb = run.wb
    assert_receive {:from_matara, "workbench/exec", _}
    assert_receive {:from_matara, "agent/start", _}
    assert_receive {:prompt, _}

    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", listing(wb))
    drain(run.id)
    crash(LlmWorker.whereis(ctx.options, run.id), run.id)
    await_replacement(run.id)

    assert_receive {:from_matara, "agent/attach", _}
    refute_received {:from_matara, "workbench/exec", _}
    refute_received {:from_matara, "workbench/destroy", _}
  end

  defp listing(wb),
    do:
      {:ok,
       %{"workbenches" => [ScriptedWorkbenchProvider.workbench(wb, "general", "ready", "r")]}}
end
