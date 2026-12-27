defmodule Matara.Execution.AgentTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.RetransmissionBuffer
  alias MataraWeb.ScriptedWorkbenchProvider

  setup do
    setup_execution()
  end

  test "an agent works through ACP and its MCP server until its session is closed",
       ctx do
    id = session(ctx.provider)

    provider =
      elem(
        start_agent(ctx,
          tool_calls: [{"inbox", %{}}],
          cost: %{"amount" => 0.5, "currency" => "USD"}
        ),
        1
      )

    wb = make_ready(provider)

    assert_receive {:from_matara, "agent/attach", %{"workbenchId" => ^wb, "lastReceived" => 0}}

    assert_receive {:session_new, %{"mcpServers" => [%{"type" => "acp", "name" => "matara"}]}}
    assert_receive {:config_option, %{"configId" => "model", "value" => "m"}}

    assert_receive {:prompt, [%{"text" => text}]}
    assert text == "Do as you are asked.\n\nDeliver"

    assert_receive {:tool_result, %{"result" => %{"content" => [%{"text" => _}]}}}
    assert_buffer_confirmed(wb)

    assert_receive {:from_matara, "messages/ack",
                    %{"workbenchId" => ^wb, "lastReceived" => seen}},
                   1_000

    assert seen > 0

    assert_receive {:from_matara, "agent/message", _}

    Execution.close_session(id)
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert_receive {:execution_session, ^id, {:workbench_destroyed, ^wb}}, 3_000

    assert failure(id) == nil
    assert [] = workbenches()
  end

  defp assert_buffer_confirmed(wb, tries \\ 40) do
    case RetransmissionBuffer.list(wb, 0) do
      [] ->
        :ok

      [{seq, _} | _] when seq > 1 ->
        :ok

      _ when tries > 0 ->
        Process.sleep(50)
        assert_buffer_confirmed(wb, tries - 1)

      buffer ->
        flunk("the buffer kept every message: #{inspect(buffer)}")
    end
  end

  test "a Harness that does not declare MCP over ACP closes the session", ctx do
    id = session(ctx.provider)
    {_agent, provider} = start_agent(ctx, capabilities: %{"session" => %{}})
    wb = make_ready(provider)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert_receive {:execution_session, ^id, %SessionClosed{}}, 3_000
    assert {"harness_unsupported", detail} = failure(id)
    assert detail =~ "cannot work with Matara"
  end

  test "an agent that exits closes the session and its Workbench is destroyed", ctx do
    id = session(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    wb = make_ready(provider)
    assert_receive {:from_matara, "agent/attach", _}

    ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{
      "workbenchId" => wb,
      "exitCode" => 3
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 2_000
    assert_receive {:execution_session, ^id, %SessionClosed{}}, 3_000

    assert {"agent_exited", "The agent exited with code 3."} = failure(id)
  end

  test "a session is placed only on a provider its Floor may use", ctx do
    session(nil)
    start_agent(ctx, [])
    Dispatcher.settle(ctx.options)

    refute_received {:from_matara, "workbench/create", _}
  end

  test "an agent's permission request is allowed", ctx do
    session(ctx.provider)
    {_agent, provider} = start_agent(ctx, permission: true)
    make_ready(provider)

    assert_receive {:permission_answer,
                    %{"outcome" => %{"outcome" => "selected", "optionId" => "yes"}}},
                   2_000
  end
end
