defmodule Matara.Execution.ReviewTest do
  use Matara.DataCase, async: true

  import Ecto.Query
  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.Execution
  alias Matara.Execution.AcpLink
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.WorkbenchLifecycle
  alias Matara.Repo
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedWorkbenchProvider

  setup ctx do
    setup_execution(Map.get(ctx, :tree, []))
  end

  defp worker(ctx, id), do: WorkbenchLifecycle.whereis(ctx.options, id)

  defp running_agent(ctx, opts \\ []) do
    id = work_item(ctx.provider)
    {agent, provider} = start_agent(ctx, opts)
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)
    assert_receive {:from_matara, "agent/start", _}
    assert_receive {:from_matara, "agent/attach", _}
    assert_receive {:prompt, _}
    if !opts[:hold], do: await_turn_end(id)
    flush()
    %{id: id, agent: agent, provider: provider, wb: wb}
  end

  defp lists(wb), do: {:ok, %{"workbenches" => [workbench(wb, "general", "ready", "r")]}}

  defp gone_unless_first(%{"lastReceived" => 0}), do: {:ok, %{"lastReceived" => 0}}
  defp gone_unless_first(_params), do: {:error, -32_006, "Messages gone"}

  defp drop(provider) do
    GenServer.stop(provider)
    assert_receive {:workbench_provider, _, :disconnected}
  end

  defp lose(ctx, run) do
    drop(run.provider)

    connect_agent(ctx, run.agent,
      attach: &gone_unless_first/1,
      script: %{"workbench/list" => lists(run.wb)}
    )
  end

  defp await(fun, tries \\ 150) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("the condition did not hold")
      true -> Process.sleep(20) && await(fun, tries - 1)
    end
  end

  defp spent(id) do
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())
    {:ok, item} = Matara.Work.fetch_work_item(id)
    item.own_spend_nano
  end

  test "a restart of the agent in the middle of a Turn does not leave the Work Item stuck", ctx do
    run = running_agent(ctx, hold: true)
    assert {:ok, %{last_turn: :running}} = WorkbenchLifecycle.status(ctx.options, run.id)

    lose(ctx, run)

    assert_receive {:from_matara, "agent/stop", _}, 1_000
    assert_receive {:prompt, [%{"text" => text}]}, 3_000
    assert text =~ "Continue where you stopped."
    assert {:ok, %{last_turn: :running}} = WorkbenchLifecycle.status(ctx.options, run.id)
  end

  @tag tree: [timings: [turn_retry: 1_000]]
  test "a restart while a failed Turn waits for its retry says continue, not the old retry",
       ctx do
    run = running_agent(ctx, hold: true)
    ScriptedAgent.release(run.agent, :error)

    await(fn ->
      match?({:ok, %{last_turn: :unfinished}}, WorkbenchLifecycle.status(ctx.options, run.id))
    end)

    lose(ctx, run)

    assert_receive {:prompt, [%{"text" => text}]}, 3_000
    assert text =~ "Continue where you stopped."
    ScriptedAgent.release(run.agent, :ok)
    refute_receive {:prompt, _}, 1_500
  end

  @tag tree: [timings: [turn_retry: 60_000]]
  test "an agent whose Turn failed is told to continue after its worker crashed", ctx do
    run = running_agent(ctx, hold: true)
    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", lists(run.wb))
    ScriptedAgent.release(run.agent, :error)
    assert {:failed, _cause} = await_turn_end(run.id)

    await(fn ->
      match?({_state, %{stream: %{unsaved?: false}}}, :sys.get_state(worker(ctx, run.id)))
    end)

    crash(worker(ctx, run.id), run.id)

    assert_receive {:prompt, [%{"text" => text}]}, 5_000
    assert text =~ "Continue where you stopped."
    refute_received {:from_matara, "agent/start", _}
  end

  test "an agent restarted in the middle of a Turn is told to continue after its worker crashed",
       ctx do
    run = running_agent(ctx, hold: true)
    drop(run.provider)
    first_attach = :counters.new(1, [])

    attach = fn
      %{"lastReceived" => 0} ->
        :counters.add(first_attach, 1, 1)

        if :counters.get(first_attach, 1) == 1,
          do: :no_answer,
          else: {:ok, %{"lastReceived" => 0}}

      _params ->
        {:error, -32_006, "Messages gone"}
    end

    connect_agent(ctx, run.agent, attach: attach, script: %{"workbench/list" => lists(run.wb)})

    assert_receive {:from_matara, "agent/attach", %{"lastReceived" => 0}}, 3_000
    crash(worker(ctx, run.id), run.id)

    assert_receive {:prompt, [%{"text" => text}]}, 5_000
    assert text =~ "Continue where you stopped."
  end

  @tag tree: [timings: [turn_retry: 1_000]]
  test "a lost connection while a failed Turn waits for its retry prompts once", ctx do
    run = running_agent(ctx, hold: true)
    ScriptedAgent.release(run.agent, :error)
    assert {:failed, _cause} = await_turn_end(run.id)

    drop(run.provider)
    connect_agent(ctx, run.agent, script: %{"workbench/list" => lists(run.wb)})

    assert_receive {:prompt, [%{"text" => text}]}, 3_000
    assert text =~ "Continue where you stopped."
    ScriptedAgent.release(run.agent, :ok)
    refute_receive {:prompt, _}, 1_500
  end

  test "an ACP link started for an agent that already has history stops it first", ctx do
    run = running_agent(ctx)
    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", lists(run.wb))

    await(fn ->
      match?({_state, %{stream: %{unsaved?: false}}}, :sys.get_state(worker(ctx, run.id)))
    end)

    link = from(l in AcpLink, where: l.workbench_id == ^run.wb)
    Repo.update_all(link, set: [client: nil])
    crash(worker(ctx, run.id), run.id)

    assert_receive {:from_matara, "agent/stop", _}, 3_000
    assert_receive {:session_resume, _}, 3_000

    await(fn ->
      match?({:ok, %{ready?: true}}, WorkbenchLifecycle.status(ctx.options, run.id))
    end)

    refute_receive {:prompt, _}, 200
  end

  test "an agent that dies right after it is started does not make a hot loop", ctx do
    id = work_item(ctx.provider)

    {_agent, provider} =
      start_agent(ctx,
        attach: fn
          %{"lastReceived" => 0} -> {:error, -32_005, "Unknown agent"}
        end
      )

    Execution.ensure_work_item(id, ctx.options)
    make_ready(provider)

    await_blocker(id)
    assert [%{reason: "agent_restarted_too_often"}] = blockers(id)

    starts =
      fn ->
        receive do
          {:from_matara, "agent/start", _} -> :start
        after
          200 -> :done
        end
      end
      |> Stream.repeatedly()
      |> Enum.take_while(&(&1 == :start))

    assert length(starts) <= 3
  end

  test "a Turn that ended while the worker was away is handled once", ctx do
    run = running_agent(ctx, hold: true)
    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", lists(run.wb))

    old = worker(ctx, run.id)
    drain(run.id)
    watch([:turn, :stop], %{work_item_id: run.id})
    crash(old, run.id)
    ScriptedAgent.release(run.agent, :error)

    await_replacement(run.id)

    assert_receive {:telemetry, [:turn, :stop], _, %{outcome: :failed, cause: {:rpc, _, _}}},
                   3_000

    await(fn ->
      match?(
        {:ok, %{retries: retries}} when retries > 0,
        WorkbenchLifecycle.status(ctx.options, run.id)
      )
    end)

    assert {:ok, %{retries: 1}} = WorkbenchLifecycle.status(ctx.options, run.id)
  end

  test "spend of a resumed session goes on from what was reported", ctx do
    run = running_agent(ctx, cost: %{"amount" => 0.5, "currency" => "USD"})
    id = run.id
    await_cost(id, 500_000_000)
    assert spent(id) == 500_000_000

    ScriptedAgent.set_cost(run.agent, %{"amount" => 0.8, "currency" => "USD"})
    lose(ctx, run)

    assert_receive {:session_resume, _}, 3_000
    amend_committed_work_item(id)
    await_cost(id, 800_000_000)
    assert spent(id) == 800_000_000
  end

  @tag capture_log: true
  test "an unsafe cumulative cost leaves the last spend report intact", ctx do
    run = running_agent(ctx, cost: %{"amount" => 0.5, "currency" => "USD"})
    await_cost(run.id, 500_000_000)
    ScriptedAgent.set_cost(run.agent, %{"amount" => 1.0e308, "currency" => "USD"})
    amend_committed_work_item(run.id)
    assert_receive {:prompt, _}
    await_turn_end(run.id)
    assert %{reported_nano: 500_000_000} = AcpLinks.fetch(run.wb)
    assert spent(run.id) == 500_000_000
  end

  test "what was reported is stored at once", ctx do
    run = running_agent(ctx, cost: %{"amount" => 0.5, "currency" => "USD"})
    await_cost(run.id, 500_000_000)
    assert %{reported_nano: 500_000_000} = AcpLinks.fetch(run.wb)
  end

  test "an agent that exits while the worker is away is not forgotten", ctx do
    run = running_agent(ctx)
    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", lists(run.wb))

    old = worker(ctx, run.id)
    crash(old, run.id)
    ScriptedAgent.exit(run.agent, 9)

    await_blocker(run.id)
    assert [%{reason: "agent_exited"}] = blockers(run.id)
  end

  test "a provider that keeps answering with an error raises a Blocker", ctx do
    id = work_item(ctx.provider)

    {_agent, provider} =
      start_agent(ctx, script: %{"agent/start" => {:error, -32_603, "Internal error"}})

    Execution.ensure_work_item(id, ctx.options)
    make_ready(provider)

    await_blocker(id)
    assert [%{reason: "agent_failed"}] = blockers(id)
  end

  test "an unknown Workbench is replaced", ctx do
    id = work_item(ctx.provider)
    counter = :counters.new(1, [])

    unknown_once = fn %{"lastReceived" => 0} ->
      :counters.add(counter, 1, 1)

      if :counters.get(counter, 1) == 1,
        do: {:error, -32_004, "Unknown Workbench"},
        else: {:ok, %{"lastReceived" => 0}}
    end

    {_agent, provider} = start_agent(ctx, attach: unknown_once)
    Execution.ensure_work_item(id, ctx.options)
    first = make_ready(provider)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => second}}, 3_000
    assert second != first
    assert [] = blockers(id)
  end

  test "a tool request is tied to the agent it came from", ctx do
    run = running_agent(ctx, tool_calls: [{"work_item", %{}}])
    assert %{generation: 0} = AcpLinks.fetch(run.wb)

    lose(ctx, run)
    assert_receive {:session_resume, _}, 3_000
    assert %{generation: 1} = AcpLinks.fetch(run.wb)
  end

  test "a Workbench that fails while its agent runs is noticed", ctx do
    run = running_agent(ctx)

    ScriptedWorkbenchProvider.notify(run.provider, "workbench/changed", %{
      "workbench" => Map.put(workbench(run.wb, "general", "failed", "r"), "message", "disk gone")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => wb}}, 2_000
    assert wb == run.wb

    await_blocker(run.id)
    assert [%{reason: "workbench_failed", detail: "disk gone"}] = blockers(run.id)
  end
end
