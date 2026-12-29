defmodule Matara.Execution.AgentTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Execution.WorkbenchLifecycle
  alias Matara.Execution.WorkerScope
  alias Matara.ExecutionEvents
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views.WorkItemInbox
  alias Matara.WorkFixtures
  alias Matara.WorkSubscribers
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
    wb = make_ready(provider)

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
    WorkSubscribers.run(WorkSubscribers.all())
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 3_000

    assert [] = blockers(id)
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

  test "a rejected result is worked on once the inbox tells of it", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    make_ready(provider)
    assert_receive {:prompt, _}
    ExecutionEvents.await_turn_end(id)

    worker = WorkerScope.scope(id)
    {:ok, _, _} = WorkFixtures.commit_work_item(worker, id, %{"understanding" => "Do it."})
    {:ok, _, _} = WorkFixtures.return_work_item(worker, id, %{"result" => "Done."})
    WorkSubscribers.run(WorkSubscribers.all())
    assert {:ok, %{last_turn: :finished}} = WorkbenchLifecycle.status(ctx.options, id)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = Work.reject_work_item(member, id, %{"reason" => "Not yet."})
    :ok = EventStore.run_in_sandbox(Projections.Inbox.projection())
    assert {:ok, _status} = WorkbenchLifecycle.status(ctx.options, id)
    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())

    assert_receive {:prompt, [%{"text" => text}]}, 1_000
    assert text =~ "1 pending"
  end

  test "a wake that cannot be read is read again after a growing delay", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    WorkSubscribers.run(WorkSubscribers.all())
    inbox = Repo.get!(WorkItemInbox, id)
    Repo.delete!(inbox)

    Execution.ensure_work_item(id, ctx.options)
    make_ready(provider)

    await_wake_delay(
      WorkbenchLifecycle.whereis(ctx.options, id),
      4 * ctx.options.timings.wake_retry
    )

    refute_received {:prompt, _}

    Repo.insert!(Ecto.put_meta(inbox, state: :built))

    assert_receive {:prompt, [%{"text" => text}]}, 1_000
    assert text =~ "Request:\nDeliver"
  end

  defp await_wake_delay(worker, delay, tries \\ 100) do
    case :sys.get_state(worker) do
      {:attached, %{delay: current}} when current >= delay ->
        :ok

      _state when tries > 0 ->
        Process.sleep(20)
        await_wake_delay(worker, delay, tries - 1)

      state ->
        flunk("the delay did not grow to #{delay}: #{inspect(state)}")
    end
  end

  test "a Harness that does not declare MCP over ACP raises a Blocker", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, capabilities: %{"session" => %{}})
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000
    assert [%{reason: "harness_unsupported", detail: detail}] = blockers(id)
    assert detail =~ "cannot work with Matara"
  end

  test "an agent that exits raises a Blocker and its Workbench is destroyed", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)
    assert_receive {:from_matara, "agent/attach", _}

    ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{
      "workbenchId" => wb,
      "exitCode" => 3
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 2_000
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000

    assert [%{reason: "agent_exited", detail: "The agent exited with code 3."}] =
             blockers(id)
  end

  test "a Work Item is placed only on a provider its Floor may use", ctx do
    id = work_item(nil)
    start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    Dispatcher.settle(ctx.options)

    refute_received {:from_matara, "workbench/create", _}
  end

  test "an agent's permission request is allowed", ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, permission: true)
    Execution.ensure_work_item(id, ctx.options)
    make_ready(provider)

    assert_receive {:permission_answer,
                    %{"outcome" => %{"outcome" => "selected", "optionId" => "yes"}}},
                   2_000
  end
end
