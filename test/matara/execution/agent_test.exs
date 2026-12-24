defmodule Matara.Execution.AgentTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Work
  alias Matara.WorkFixtures
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  setup do
    setup_execution()
  end

  test "an agent works through ACP, the Work Item MCP and its Turns until the Work Item ends",
       ctx do
    id = work_item(ctx.provider)

    provider =
      elem(
        start_agent(ctx,
          tool_calls: [{"work_item", %{}}],
          cost: %{"amount" => 0.5, "currency" => "USD"}
        ),
        1
      )

    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(ctx, provider)

    assert_receive {:from_matara, "agent/attach", %{"workbenchId" => ^wb, "lastReceived" => 0}}

    assert_receive {:session_new, %{"mcpServers" => [%{"type" => "acp", "name" => "matara"}]}}
    assert_receive {:config_option, %{"configId" => "model", "value" => "m"}}

    assert_receive {:prompt, [%{"text" => text}]}
    assert text =~ "You are the Station Worker"
    assert text =~ "Request:\nDeliver"

    assert_receive {:tool_result, %{"result" => %{"content" => [%{"text" => view}]}}}
    assert %{"id" => ^id} = JSON.decode!(view)
    assert_buffer_confirmed(wb)

    assert_receive {:from_matara, "messages/ack",
                    %{"workbenchId" => ^wb, "lastReceived" => seen}},
                   1_000

    assert seen > 0

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    assert_receive {:from_matara, "agent/message", _}

    WorkFixtures.cancel_work_item(member, id, %{})
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all(ctx.options))
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 3_000

    assert [] = blockers(ctx, id)
    assert {:ok, []} = Execution.list_workbenches(@owner)
    {:ok, item} = Work.fetch_work_item(id)
    assert item.own_spend_nano == 500_000_000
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

  test "a Harness that does not declare MCP over ACP raises a Blocker", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, capabilities: %{})
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(ctx, provider)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000
    assert [%{reason: "harness_unsupported", detail: detail}] = blockers(ctx, id)
    assert detail =~ "cannot work with Matara"
  end

  test "an agent that exits raises a Blocker and its Workbench is destroyed", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(ctx, provider)
    assert_receive {:from_matara, "agent/attach", _}

    ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{
      "workbenchId" => wb,
      "exitCode" => 3
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 2_000
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000

    assert [%{reason: "agent_exited", detail: "The agent exited with code 3."}] =
             blockers(ctx, id)
  end

  test "a Work Item is placed only on a provider its Floor may use", ctx do
    id = work_item(nil)
    start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)

    assert {:ok, "no connected Workbench Provider is granted to the Floor"} =
             Execution.explain_wait(@owner, id, ctx.options)
  end

  test "an agent's permission request is allowed", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, permission: true)
    Execution.ensure_work_item(id, ctx.options)
    make_ready(ctx, provider)

    assert_receive {:permission_answer,
                    %{"outcome" => %{"outcome" => "selected", "optionId" => "yes"}}},
                   2_000
  end
end
