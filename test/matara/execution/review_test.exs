defmodule Matara.Execution.ReviewTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.Execution
  alias Matara.Execution.Conversation
  alias Matara.Execution.Conversations
  alias Matara.Execution.Dispatcher
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedWorkbenchProvider

  setup do
    setup_execution()
  end

  defp worker(id), do: :sys.get_state(Dispatcher).workers[id]

  defp running_agent(ctx, opts \\ []) do
    id = work_item(ctx.provider)
    {agent, provider} = start_agent(ctx, opts)
    Execution.ensure_work_item(id)
    wb = make_ready(provider)
    assert_receive {:from_matara, "agent/start", _}
    assert_receive {:from_matara, "agent/attach", _}
    assert_receive {:prompt, _}
    flush()
    %{id: id, agent: agent, provider: provider, wb: wb}
  end

  defp flush do
    receive do
      _message -> flush()
    after
      300 -> :ok
    end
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
    assert {:ok, %{prompting?: true}} = Conversation.status(run.id)

    lose(ctx, run)

    assert_receive {:from_matara, "agent/stop", _}, 1_000
    assert_receive {:prompt, [%{"text" => text}]}, 3_000
    assert text =~ "restarted"
    assert run.id |> worker() |> :sys.get_state() |> Map.fetch!(:turn) == :prompting
  end

  test "a Conversation started for an agent that already has history stops it first", ctx do
    run = running_agent(ctx)
    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", lists(run.wb))

    assert :ok = Conversation.close(run.id)
    GenServer.stop(worker(run.id), :boom)

    assert_receive {:from_matara, "agent/stop", _}, 3_000
    assert_receive {:prompt, [%{"text" => text}]}, 3_000
    assert text =~ "restarted"
  end

  test "an agent that dies right after it is started does not make a hot loop", ctx do
    id = work_item(ctx.provider)

    {_agent, provider} =
      start_agent(ctx,
        attach: fn
          %{"lastReceived" => 0} -> {:error, -32_005, "Unknown agent"}
        end
      )

    Execution.ensure_work_item(id)
    make_ready(provider)

    await(fn -> match?([%{reason: "agent_restarted_too_often"}], blockers(id)) end)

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

    old = worker(run.id)
    GenServer.stop(old, :boom)
    ScriptedAgent.release(run.agent, :error)

    await(fn -> worker(run.id) not in [nil, old] end)
    await(fn -> :sys.get_state(worker(run.id)).retries > 0 end)
    assert :sys.get_state(worker(run.id)).retries == 1
  end

  test "spend continues from zero after a new session", ctx do
    run = running_agent(ctx, cost: %{"amount" => 0.5, "currency" => "USD"})
    id = run.id
    await(fn -> spent(id) == 500_000_000 end)

    ScriptedAgent.set_cost(run.agent, %{"amount" => 0.3, "currency" => "USD"})
    lose(ctx, run)

    assert_receive {:prompt, [%{"text" => text}]}, 3_000
    assert text =~ "restarted"
    await(fn -> spent(id) == 800_000_000 end)
  end

  test "what was reported is stored at once", ctx do
    run = running_agent(ctx)
    assert :ok = Conversation.report(run.id, 123)
    assert %{reported_nano: 123} = Conversations.fetch(run.wb)
  end

  test "an agent that exits while the worker is away is not forgotten", ctx do
    run = running_agent(ctx)
    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", lists(run.wb))

    old = worker(run.id)
    GenServer.stop(old, :boom)

    ScriptedWorkbenchProvider.notify(run.provider, "agent/exited", %{
      "workbenchId" => run.wb,
      "exitCode" => 9
    })

    await(fn -> match?([%{reason: "agent_exited"}], blockers(run.id)) end)
  end

  test "a provider that keeps answering with an error raises a Blocker", ctx do
    id = work_item(ctx.provider)

    {_agent, provider} =
      start_agent(ctx, script: %{"agent/start" => {:error, -32_603, "Internal error"}})

    Execution.ensure_work_item(id)
    make_ready(provider)

    await(fn -> match?([%{reason: "agent_failed"}], blockers(id)) end)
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
    Execution.ensure_work_item(id)
    first = make_ready(provider)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => second}}, 3_000
    assert second != first
    assert [] = blockers(id)
  end

  test "a tool request is tied to the agent it came from", ctx do
    run = running_agent(ctx, tool_calls: [{"work_item", %{}}])
    assert %{generation: 0} = Conversations.fetch(run.wb)

    lose(ctx, run)
    assert_receive {:prompt, _}, 3_000
    assert %{generation: 1} = Conversations.fetch(run.wb)

    assert {:error, :unknown_request} =
             Conversation.answer(run.id, "0:tool-0", {:mcp, %{content: []}})
  end

  test "an intro prompt is accepted once", ctx do
    run = running_agent(ctx)
    assert {:error, :already_introduced} = Conversation.prompt(run.id, "again", true)
  end

  test "a message that does not fit on the wire takes no number", ctx do
    run = running_agent(ctx)
    before = Conversations.fetch(run.wb).sent

    assert {:error, :too_large} =
             Conversation.prompt(run.id, String.duplicate("x", 8_000_000))

    assert Conversations.fetch(run.wb).sent == before
  end

  test "the conversations do not share a small restart limit" do
    assert %{max_restarts: restarts} = :sys.get_state(Matara.Execution.ConversationSupervisor)
    assert restarts >= 100
  end
end
