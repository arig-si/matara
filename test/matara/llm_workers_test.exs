defmodule Matara.LlmWorkersTest do
  use Matara.DataCase, async: true
  use Oban.Testing, repo: Matara.Repo

  import Matara.LlmWorkersFixtures

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.Events.CostReported
  alias Matara.Execution.Events.SessionBusy
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.SessionOpened
  alias Matara.Execution.Events.TextWritten
  alias Matara.Execution.Events.WorkbenchPlaced
  alias Matara.Execution.Events.WorkbenchWaitStarted
  alias Matara.Ids
  alias Matara.LlmWorkers
  alias Matara.LlmWorkers.RetryTurn
  alias Matara.Timesheets
  alias Matara.Work

  setup :assigned_work_order

  setup do
    hear_work()
  end

  defp session(ctx) do
    {:ok, session} = Execution.fetch_open_session(llm_worker(ctx.root).session_id)
    session
  end

  defp in_turn(ctx),
    do: happened(ctx.root, [%SessionOpened{restarted: false}, %SessionBusy{prompted: true}])

  defp fail_turn(ctx), do: happened(ctx.root, [%SessionIdle{outcome: :failed, error: "boom"}])

  defp blockers(ctx) do
    hear_work()
    Work.get_work_item!(ctx.member, ctx.root).blockers
  end

  describe "preparing" do
    test "a new Work Item gets an LLM Worker and a session told about it", ctx do
      assert %{state: :preparing} = llm_worker(ctx.root)

      session = session(ctx)
      assert session.principal.id == ctx.root
      assert session.instructions =~ "You are the Station Worker"
      assert %{"workItemId" => id, "station" => station} = session.context
      assert id == ctx.root
      assert %{"MATARA_WORK_ITEM_ID" => ^id, "MATARA_STATION" => ^station} = session.env
      assert session.prompt == nil
    end

    test "hearing of the Work Item again changes nothing", ctx do
      before = llm_worker(ctx.root)
      {:ok, item} = Work.fetch_work_item(ctx.root)
      assert {:ok, same} = LlmWorkers.Preparation.assign_llm_worker(item)
      assert same.id == before.id
      assert same.session_id == before.session_id
    end
  end

  describe "following" do
    test "the first prompt is the request, once the session is open", ctx do
      happened(ctx.root, [%SessionOpened{restarted: false}])

      assert %{state: :stopped, opening: :first} = llm_worker(ctx.root)
      assert session(ctx).prompt =~ "Request:\nDeliver"
    end

    test "a restarted session is told that it was", ctx do
      in_turn(ctx)
      happened(ctx.root, [%SessionIdle{outcome: :interrupted, text: "Half"}])
      assert %{state: :preparing, turns: [turn]} = llm_worker(ctx.root)
      assert %{outcome: :interrupted, commentary: ["Half"], closing_message: nil} = turn

      happened(ctx.root, [%SessionOpened{restarted: true}])
      assert session(ctx).prompt =~ "was restarted"
    end

    test "Commentary and the Closing Message of a Turn are kept apart", ctx do
      in_turn(ctx)

      happened(ctx.root, [
        %TextWritten{text: "Let me look."},
        %TextWritten{text: "Now I pack."},
        %SessionIdle{outcome: :done, text: "Packed."}
      ])

      assert %{state: :stopped, opening: nil, turns: [turn]} = llm_worker(ctx.root)
      assert turn.commentary == ["Let me look.", "Now I pack."]
      assert %{outcome: :done, closing_message: "Packed.", ended_at: %DateTime{}} = turn
      assert session(ctx).prompt == nil
    end

    test "what arrives in the inbox is told once the Turn has ended", ctx do
      in_turn(ctx)
      {:ok, _, _} = commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})

      {:ok, _, _} =
        Work.change_budget(ctx.member, ctx.root, %{"delta_nano" => 500})

      hear_work()
      assert session(ctx).prompt == nil

      happened(ctx.root, [%SessionIdle{outcome: :done}])
      assert session(ctx).prompt =~ "1 pending"
      assert {:ok, "1 new, oldest first:" <> _} = LlmWorkers.read_inbox(ctx.supplier, ctx.root)
    end

    test "a failed Turn is tried again three times, then blocks the Work Item", ctx do
      in_turn(ctx)

      for failed_turns <- 1..3 do
        fail_turn(ctx)
        args = %{llm_worker_id: llm_worker(ctx.root).id, failed_turns: failed_turns}
        assert_enqueued(worker: RetryTurn, args: args)
        assert session(ctx).prompt == nil

        assert :ok = perform_job(RetryTurn, args)
        assert session(ctx).prompt =~ "ended with an error: boom"
        happened(ctx.root, [%SessionBusy{prompted: true}])
      end

      fail_turn(ctx)
      assert session(ctx).close_requested_at

      closed(ctx.root)
      assert [%{reason: "gave_up", detail: detail}] = blockers(ctx)
      assert detail =~ "4 Turns in a row: boom"
      assert %{state: :blocked} = llm_worker(ctx.root)
    end

    test "a Turn the LLM Worker started by itself does not cancel the retry of a failed one",
         ctx do
      in_turn(ctx)
      fail_turn(ctx)
      args = %{llm_worker_id: llm_worker(ctx.root).id, failed_turns: 1}

      happened(ctx.root, [%SessionBusy{prompted: false}])
      assert {:snooze, 1} = perform_job(RetryTurn, args)

      happened(ctx.root, [%SessionIdle{outcome: :done}])
      assert %{failed_turns: 1} = llm_worker(ctx.root)
      assert :ok = perform_job(RetryTurn, args)
      assert session(ctx).prompt =~ "ended with an error: boom"

      happened(ctx.root, [%SessionBusy{prompted: true}, %SessionIdle{outcome: :done}])
      assert %{failed_turns: 0} = llm_worker(ctx.root)
    end

    test "spend is reported once however often it is heard", ctx do
      happened(ctx.root, [%CostReported{amount_nano: 40, model: "m"}])
      hear_session()
      hear_work()

      assert {:ok, %{own_spend_nano: 40}} = Work.fetch_work_item(ctx.root)
    end

    test "Timesheets hears of the wait for a Workbench and of the Turn", ctx do
      happened(ctx.root, [
        %WorkbenchWaitStarted{reason: "no offer"},
        %WorkbenchPlaced{workbench_id: Ids.new_workbench_id()}
      ])

      in_turn(ctx)
      {:ok, timesheet} = Timesheets.fetch_timesheet(Scope.system(), ctx.root)

      assert %{lines: [wait, turn]} = Timesheets.preload(timesheet)
      assert %{kind: :workbench_wait, reason: "no offer", ended_at: %DateTime{}} = wait
      assert %{kind: :turn, ended_at: nil} = turn
    end
  end

  describe "closing" do
    test "the session of a Work Item that ended is closed, and the LLM Worker ends", ctx do
      in_turn(ctx)
      {:ok, _, _} = cancel_work_item(ctx.member, ctx.root, %{})
      hear_work()
      assert session(ctx).close_requested_at

      closed(ctx.root)
      assert %{state: :ended, ended_at: %DateTime{}} = llm_worker(ctx.root)
      assert [] = blockers(ctx)
    end

    test "a session that failed blocks the Work Item until its Blocker is cleared", ctx do
      in_turn(ctx)
      old = llm_worker(ctx.root).session_id
      closed(ctx.root, {:failure, "agent_exited", "The agent exited."})

      assert [%{id: blocker_id, reason: "agent_exited"}] = blockers(ctx)
      assert %{state: :blocked, session_id: ^old} = llm_worker(ctx.root)

      {:ok, _, _} = Work.clear_blocker(ctx.member, ctx.root, to_string(blocker_id), %{})
      hear_work()

      assert %{state: :preparing, session_version: 0} = llm_worker(ctx.root)
      assert session(ctx).id != old
    end

    test "a blocked Work Item that is cancelled ends its LLM Worker", ctx do
      closed(ctx.root, {:failure, "setup_failed", "No."})
      {:ok, _, _} = cancel_work_item(ctx.member, ctx.root, %{})
      hear_work()

      assert %{state: :ended} = llm_worker(ctx.root)
    end
  end
end
