defmodule Matara.Execution.RejoinTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.Execution
  alias Matara.Execution.Conversations
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.LlmWorker
  alias Matara.Work
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedWorkbenchProvider

  @resume %{
    "mcpCapabilities" => %{"acp" => true},
    "sessionCapabilities" => %{"resume" => %{}}
  }

  setup do
    setup_execution()
  end

  defp worker(ctx, id), do: LlmWorker.whereis(ctx.options, id)

  defp running_agent(ctx, opts \\ []) do
    id = work_item(ctx.provider)
    {agent, provider} = start_agent(ctx, opts)
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(ctx, provider)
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

  defp await(fun, tries \\ 100) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("the condition did not hold")
      true -> Process.sleep(20) && await(fun, tries - 1)
    end
  end

  defp prompt_when_idle(ctx, id, text) do
    await(fn -> LlmWorker.prompt(ctx.options, id, text) == :ok end)
  end

  test "a provider that connects again gets what it has not received", ctx do
    run = running_agent(ctx)
    drop(run.provider)

    prompt_when_idle(ctx, run.id, "while you were away")
    seq = ScriptedAgent.received(run.agent) + 1

    connect_agent(ctx, run.agent, script: %{"workbench/list" => lists(run.wb)})

    assert_receive {:from_matara, "agent/attach", %{"lastReceived" => seen}}
    assert seen > 0

    assert_receive {:from_matara, "agent/message", %{"seq" => ^seq, "message" => message}}, 1_000
    assert message =~ "while you were away"
    refute_received {:from_matara, "agent/message", %{"message" => "{\"id\":1" <> _}}
  end

  test "a worker that crashes is replaced by one that rejoins the agent from what was stored",
       ctx do
    run = running_agent(ctx)
    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", lists(run.wb))
    old = worker(ctx, run.id)

    drain(run.id)
    GenServer.stop(old, :boom)
    await_replacement(run.id)

    assert_receive {:from_matara, "agent/attach", %{"lastReceived" => seen}}, 1_000
    assert seen > 0

    await_rejoined(run.id)
    assert {:ok, %{state: :conversing, ready?: true}} = LlmWorker.status(ctx.options, run.id)

    refute_received {:from_matara, "agent/start", _}
    refute_received {:session_new, _}

    assert :ok = prompt_when_idle(ctx, run.id, "still there?")
    assert_receive {:prompt, [%{"text" => "still there?"}]}, 1_000
  end

  test "a Matara restart in the middle of a Turn rejoins the agent and the Turn finishes", ctx do
    run = running_agent(ctx, hold: true)
    ScriptedWorkbenchProvider.script(run.provider, "workbench/list", lists(run.wb))

    Supervisor.terminate_child(ctx.options.supervisor, Dispatcher)

    shutdown_workers(ctx.options)
    drain(run.id)

    assert worker(ctx, run.id) == nil
    assert %{request_kind: :prompt} = Conversations.fetch(run.wb)

    watch([:turn, :start], %{work_item_id: run.id})
    Supervisor.restart_child(ctx.options.supervisor, Dispatcher)
    Dispatcher.sweep(ctx.options)

    await_rejoined(run.id)
    assert_receive {:telemetry, [:turn, :start], _, %{intro?: false}}
    assert {:ok, %{prompting?: true, ready?: true}} = LlmWorker.status(ctx.options, run.id)
    refute_received {:session_new, _}

    ScriptedAgent.release(run.agent, :ok)
    await(fn -> match?({:ok, %{prompting?: false}}, LlmWorker.status(ctx.options, run.id)) end)
  end

  test "when the provider's messages are gone, the agent is stopped, started and prompted again",
       ctx do
    run = running_agent(ctx)
    drop(run.provider)

    connect_agent(ctx, run.agent,
      attach: &gone_unless_first/1,
      script: %{"workbench/list" => lists(run.wb)}
    )

    assert_receive {:from_matara, "agent/stop", %{"workbenchId" => wb}}, 1_000
    assert wb == run.wb
    assert_receive {:from_matara, "agent/start", %{"workbenchId" => ^wb}}, 1_000
    assert_receive {:from_matara, "agent/attach", %{"lastReceived" => 0}}, 1_000
    assert_receive {:session_new, _}, 1_000
    assert_receive {:prompt, [%{"text" => text}]}, 2_000
    assert text =~ "restarted"
    assert text =~ "work_item"
  end

  test "an agent that can resume its session is resumed, and gets its model again", ctx do
    run = running_agent(ctx, capabilities: @resume)
    drop(run.provider)

    connect_agent(ctx, run.agent,
      attach: &gone_unless_first/1,
      script: %{"workbench/list" => lists(run.wb)}
    )

    assert_receive {:from_matara, "agent/stop", _}, 1_000
    assert_receive {:session_resume, %{"sessionId" => "s1", "cwd" => "/workspace"}}, 2_000
    assert_receive {:config_option, %{"value" => "m"}}, 1_000
    assert_receive {:prompt, [%{"text" => text}]}, 2_000
    assert text =~ "restarted"
  end

  test "a resume that lists no config options still gets the model set", ctx do
    run = running_agent(ctx, capabilities: @resume, resume_options: false)
    drop(run.provider)

    connect_agent(ctx, run.agent,
      attach: &gone_unless_first/1,
      script: %{"workbench/list" => lists(run.wb)}
    )

    assert_receive {:session_resume, _}, 2_000
    assert_receive {:config_option, %{"configId" => "model", "value" => "m"}}, 1_000
    assert_receive {:prompt, [%{"text" => text}]}, 2_000
    assert text =~ "restarted"
  end

  test "an agent that no longer exists is started again without being stopped", ctx do
    run = running_agent(ctx)
    drop(run.provider)

    unknown = fn
      %{"lastReceived" => 0} ->
        {:ok, %{"lastReceived" => 0}}

      _params ->
        ScriptedAgent.reset(run.agent)
        {:error, -32_005, "Unknown agent"}
    end

    connect_agent(ctx, run.agent, attach: unknown, script: %{"workbench/list" => lists(run.wb)})

    assert_receive {:from_matara, "agent/start", _}, 1_000
    assert_receive {:prompt, [%{"text" => text}]}, 2_000
    assert text =~ "restarted"
    refute_received {:from_matara, "agent/stop", _}
  end

  test "a third stop of one agent within ten minutes raises a Blocker instead", ctx do
    run = running_agent(ctx)

    for _round <- 1..2 do
      provider = lose(ctx, run)
      assert_receive {:from_matara, "agent/stop", _}, 1_000
      assert_receive {:prompt, _}, 3_000

      await(fn ->
        match?({:ok, %{ready?: true, prompting?: false}}, LlmWorker.status(ctx.options, run.id))
      end)

      await(fn -> ScriptedAgent.received(run.agent) >= 4 end)
      flush()
      Process.put(:provider, provider)
    end

    lose(ctx, run)
    assert_receive {:from_matara, "workbench/destroy", _}, 2_000
    refute_received {:from_matara, "agent/stop", _}
    await_blocker(run.id)
    assert [%{reason: "agent_restarted_too_often"}] = blockers(ctx, run.id)
    assert {:ok, %{state: _}} = Work.fetch_work_item(run.id)
  end

  defp lose(ctx, run) do
    case Process.get(:provider) do
      nil -> drop(run.provider)
      provider -> drop(provider)
    end

    connect_agent(ctx, run.agent,
      attach: &gone_unless_first/1,
      script: %{"workbench/list" => lists(run.wb)}
    )
  end
end
