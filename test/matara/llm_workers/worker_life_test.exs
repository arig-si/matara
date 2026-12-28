defmodule Matara.LlmWorkers.WorkerLifeTest do
  use Matara.DataCase, async: true
  use Oban.Testing, repo: Matara.Repo

  import ExUnit.CaptureLog
  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.Events.SessionLost
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.RetryTurn
  alias Matara.Work
  alias Matara.WorkFixtures
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedWorkbenchProvider

  setup do
    setup_execution()
  end

  test "a Work Item waits, gets a Worker, is worked on and gives its Workbench back", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)

    assert_worker(id, :waiting)
    assert [] = llm_workers(id)

    {_agent, provider} =
      start_agent(ctx,
        tool_calls: [{"work_item", %{}}],
        says: ["I read my item first.", "It is clear, I wait."]
      )

    wb = make_ready(provider)

    assert_receive {:prompt, [%{"text" => opening}]}, 3_000
    assert opening =~ "Request:\nDeliver"
    refute opening =~ "Another Worker"
    assert :done = await_idle(id)
    assert_worker(id, :working)

    assert [%{ended_at: nil, turns: [turn]}] = await_turns_ended(id)

    assert %{outcome: :done, closing_message: "It is clear, I wait."} = turn
    assert [%{text: "I read my item first."}] = turn.in_turn_messages

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    await(fn -> match?([%{ended_at: %DateTime{}}], llm_workers(id)) end)
    assert [{"worker_assigned", nil}, {"worker_started", nil}] = life(id)
  end

  test "there is no LLM Worker while there is no capacity", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)

    refute_receive {:session_new, _}, 200
    assert_worker(id, :waiting)
    assert [] = llm_workers(id)
  end

  test "a lost session makes the Worker gone, and a new one takes over in the same Workbench",
       ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)

    {agent, provider} = start_agent(ctx, hold: true, refuses_resume: true)
    wb = make_ready(provider)
    assert_receive {:prompt, _}, 3_000
    await(fn -> match?([%{turns: [_running]}], llm_workers(id)) end)

    capture_log(fn ->
      ScriptedAgent.exit(agent, 1)
      assert_receive {:session_resume, _}, 3_000
      assert_receive {:execution_work_item, ^id, %SessionLost{reason: :not_resumed}}, 3_000
      assert_receive {:session_new, _}, 3_000
      assert_receive {:prompt, [%{"text" => text}]}, 3_000
      assert text =~ "Request:\nDeliver"
      assert text =~ "Another Worker had this item before you and is gone."
    end)

    refute_received {:from_matara, "workbench/create", _}
    refute_received {:from_matara, "workbench/destroy", _}
    assert_worker(id, :working)

    await(fn -> match?([_, %{turns: [_running]}], llm_workers(id)) end)
    assert [gone, next] = llm_workers(id)
    assert %{ended_at: %DateTime{}, turns: [%{outcome: :interrupted}]} = gone
    assert %{ended_at: nil} = next
    assert gone.harness_id != next.harness_id
    {:ok, [workbench]} = Execution.list_workbenches(%Scope{kind: :user, role: :owner})
    assert to_string(workbench.id) == wb

    assert [
             {"worker_assigned", nil},
             {"worker_started", nil},
             {"worker_gone", "It stopped and could not go on where it was."},
             {"worker_assigned", nil},
             {"worker_started", nil}
           ] = life(id)

    assert [] = blockers(id)
  end

  test "a lost Workbench makes the Worker gone, and the Work Item is blocked", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)
    {_agent, provider} = start_agent(ctx, hold: true)
    wb = make_ready(provider)
    assert_receive {:prompt, _}, 3_000

    capture_log(fn ->
      ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
        "workbench" => ScriptedWorkbenchProvider.workbench(wb, "general", "failed", "r")
      })

      await_blocker(id)
      await(fn -> match?([%{ended_at: %DateTime{}}], llm_workers(id)) end)
    end)

    assert_worker(id, :waiting)
    assert {"worker_gone", "Its place of work is gone."} = List.last(life(id))
  end

  test "a failed Turn is tried again, and the LLM Worker is told of the error", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)
    {agent, provider} = start_agent(ctx, hold: true)
    make_ready(provider)
    assert_receive {:prompt, _}, 3_000

    ScriptedAgent.release(agent, :error)
    assert :failed = await_idle(id)
    await(fn -> match?([_ | _], all_enqueued(worker: RetryTurn)) end)
    Oban.drain_queue(queue: :default, with_scheduled: true)

    assert_receive {:prompt, [%{"text" => text}]}, 3_000
    assert text =~ "Your last turn ended with an error"
    await(fn -> match?([%{turns: [%{outcome: :failed}, %{ended_at: nil}]}], llm_workers(id)) end)
  end

  test "four failed Turns in a row raise a Blocker", ctx do
    id = work_item(ctx.provider)
    Execution.ensure_work_item(id, ctx.options)
    {agent, provider} = start_agent(ctx, hold: true)
    make_ready(provider)

    for round <- 1..4 do
      assert_receive {:prompt, _}, 3_000
      ScriptedAgent.release(agent, :error)
      assert :failed = await_idle(id)

      if round < 4 do
        await(fn -> match?([_ | _], all_enqueued(worker: RetryTurn)) end)
        Oban.drain_queue(queue: :default, with_scheduled: true)
      end
    end

    await(fn -> match?([%{reason: "gave_up"}], blockers(id)) end)
    assert [%{detail: "The LLM Worker failed 4 Turns in a row: " <> _}] = blockers(id)
    await(fn -> match?([%{ended_at: %DateTime{}}], llm_workers(id)) end)
    assert_worker(id, :waiting)
  end

  defp assert_worker(id, state) do
    await(fn -> match?({:ok, %{worker_state: ^state}}, Work.fetch_work_item(id)) end)
  end

  defp await_turns_ended(id) do
    await(fn ->
      Enum.all?(llm_workers(id), &match?([%{ended_at: %DateTime{}}], &1.turns))
    end)

    llm_workers(id)
  end

  defp llm_workers(id) do
    Repo.all(
      from llm_worker in LlmWorker,
        where: llm_worker.work_item_id == ^id,
        order_by: llm_worker.id,
        preload: [turns: :in_turn_messages]
    )
  end

  defp life(id) do
    {:ok, item} = Work.fetch_work_item(id)
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    kinds = %{"kind" => "worker_assigned,worker_started,worker_gone"}
    {:ok, page} = Work.list_history(member, to_string(item.work_order_id), kinds)
    for entry <- page.data, do: {entry.kind, entry.detail["reason"]}
  end

  defp await(holds?, tries \\ 300) do
    cond do
      holds?.() -> :ok
      tries == 0 -> flunk("the condition did not hold")
      true -> Process.sleep(10) && await(holds?, tries - 1)
    end
  end
end
