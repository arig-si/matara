defmodule MataraWeb.Work.WorkOrderLive.Data.ReadTest do
  use Matara.DataCase, async: false

  import Matara.WorkOrderPageFixtures

  alias Matara.Access.Scope
  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Work.WorkOrderLive.Data.Read

  setup do
    floor_with_stations()
  end

  defp read(ctx, order) do
    settle(ctx)
    {:ok, slices} = Read.read(ctx.customer, order.id)
    slices
  end

  defp started(ctx) do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    work(ctx, runner, order.root_item_id)
    {order, runner}
  end

  describe "a submitted Work Order" do
    test "waits for the Station to commit", ctx do
      slices = read(ctx, submit(ctx))

      assert slices.summary.stage == :submitted
      assert slices.summary.ended_at == nil

      assert %{
               state: "in_handoff",
               label: "Submitted",
               detail: "Waiting for the builder to commit",
               step: 1,
               steps: 5,
               next: "Committed"
             } = slices.summary.phase

      assert %{first_sentence: "Build the page.", revision: 1, budget_nano: 1_000_000_000} =
               slices.summary

      assert slices.summary.submitted_by =~ "@"
      assert slices.needs_you.asks == []
      assert slices.outcome.status == :none
      refute slices.gantt.shown?
    end
  end

  describe "a Work Order in work" do
    test "puts the Work Order at In work and shows the Gantt running", ctx do
      {order, _runner} = started(ctx)
      slices = read(ctx, order)

      assert slices.summary.stage == :started

      assert %{state: "in_work", label: "In work", next: "Delivered", detail: nil, step: 3} =
               slices.summary.phase

      assert %{total: 1, done: 0, now: ["Ship the page"]} = slices.summary.items

      assert slices.gantt.shown?
      assert %DateTime{} = slices.gantt.now
      assert slices.gantt.ended_at == nil
    end

    test "counts the Work Items done and what is happening to the rest", ctx do
      {order, runner} = started(ctx)
      child = child(runner, order.root_item_id)
      child_runner = runner(ctx, child.id)
      commit(child_runner, child.id)
      work(ctx, child_runner, child.id)

      assert %{total: 2, done: 0, now: ["Check it"]} = read(ctx, order).summary.items
    end

    test "an open Ask is a card that stops the Work Item it blocks", ctx do
      {order, runner} = started(ctx)

      {:ok, _} =
        Work.post_ask(runner, order.root_item_id, %{"text" => "Which release?", "wait" => true})

      {:ok, _} =
        Work.post_ask(runner, order.root_item_id, %{"text" => "Any colors?", "wait" => false})

      slices = read(ctx, order)

      assert [
               %{text: "Which release?", stopped_title: "Ship the page"},
               %{text: "Any colors?"} | _
             ] =
               slices.needs_you.asks

      assert slices.summary.phase.detail == "1 Ask waiting for your answer"
    end
  end

  describe "a paused Work Order" do
    test "says it is paused and asks for budget", ctx do
      {order, runner} = started(ctx)
      spend(runner, order.root_item_id, 1_010_000_000)
      slices = read(ctx, order)

      assert %{state: "paused", detail: "Out of budget", next: "In work"} =
               slices.summary.phase

      assert %{now: []} = slices.summary.items

      assert %{
               spent_nano: 1_010_000_000,
               budget_nano: 1_000_000_000,
               paused_at: %DateTime{},
               stopped: ["builder"]
             } = slices.needs_you.out_of_budget

      assert slices.summary.paused_at
    end
  end

  describe "a pushed back Work Order" do
    test "says it is pushed back and offers the amendment", ctx do
      order = submit(ctx)
      runner = runner(ctx, order.root_item_id)

      {:ok, _} =
        Work.act(runner, order.root_item_id, "push_back", %{"reasons" => "Which one?"})

      slices = read(ctx, order)

      assert %{
               state: "pushed_back",
               label: "Pushed back",
               detail: "Round 1 of" <> _,
               step: 2,
               steps: 6,
               next: "Committed"
             } = slices.summary.phase

      assert %{text: "Which one?", round: 1, title: "Ship the page", request: "Build the page."} =
               slices.needs_you.pushed_back
    end

    test "has nothing to answer once the amendment is sent", ctx do
      order = submit(ctx)
      runner = runner(ctx, order.root_item_id)

      {:ok, _} =
        Work.act(runner, order.root_item_id, "push_back", %{"reasons" => "Which one?"})

      {:ok, _} = Work.act(ctx.customer, order.root_item_id, "amend", %{"reply" => "This one."})

      assert read(ctx, order).needs_you.pushed_back == nil
    end
  end

  describe "a delivered Work Order" do
    test "is waiting for review", ctx do
      {order, runner} = started(ctx)
      deliver(runner, order.root_item_id, "All done.")
      slices = read(ctx, order)

      assert %{
               state: "in_review",
               label: "Delivered",
               detail: "Waiting for your review",
               step: 4,
               next: "Accepted"
             } = slices.summary.phase

      assert %{result: "All done.", attempt: 1} = slices.needs_you.delivery
      assert %{status: :delivered, result: "All done.", decided_at: nil} = slices.outcome
    end

    test "rejected, it starts a second attempt and keeps the first", ctx do
      {order, runner} = started(ctx)
      deliver(runner, order.root_item_id, "First try.")
      {:ok, _} = Work.act(ctx.customer, order.root_item_id, "reject", %{"reason" => "Shorter"})
      slices = read(ctx, order)

      assert slices.needs_you.delivery == nil
      assert [%{attempt: 1, decision: %{kind: :rejected}}] = slices.outcome.rejected
      assert %{state: "in_work", detail: "Second attempt"} = slices.summary.phase

      deliver(runner, order.root_item_id, "Second try.")
      slices = read(ctx, order)

      assert %{attempt: 2} = slices.needs_you.delivery

      assert %{label: "Delivered", next: "Accepted"} = slices.summary.phase

      assert length(slices.outcome.rejected) == 1
    end
  end

  describe "an ended Work Order" do
    test "accepted: all steps done, totals, no counters, nothing needs the customer", ctx do
      {order, runner} = started(ctx)
      deliver(runner, order.root_item_id, "All done.")
      {:ok, _} = Work.act(ctx.customer, order.root_item_id, "accept", %{})
      slices = read(ctx, order)

      assert %{state: "accepted", label: "Accepted", step: 5, next: nil, duration: nil, at: at} =
               slices.summary.phase

      assert is_binary(at)
      assert %DateTime{} = slices.summary.ended_at
      assert %{now: []} = slices.summary.items
      assert %{status: :accepted, result: "All done.", attempt: 1} = slices.outcome
      assert %DateTime{} = slices.outcome.decided_at
      assert slices.needs_you.delivery == nil
      assert slices.needs_you.asks == []
      assert slices.needs_you.out_of_budget == nil
      assert slices.gantt.now == nil
      assert %DateTime{} = slices.gantt.ended_at
    end

    test "cancelled: stops at Cancelled with its reason and an open Ask no longer needs the customer",
         ctx do
      {order, runner} = started(ctx)

      {:ok, _} =
        Work.post_ask(runner, order.root_item_id, %{"text" => "Which release?", "wait" => true})

      {:ok, _} =
        Work.act(ctx.customer, order.root_item_id, "cancel", %{"reason" => "Not needed"})

      slices = read(ctx, order)

      assert %{state: "cancelled", label: "Cancelled", step: nil, next: nil} =
               slices.summary.phase

      assert %{status: :cancelled, cancel_reason: "Not needed"} = slices.outcome
      assert slices.needs_you.asks == []
      assert slices.gantt.now == nil
      assert %{now: []} = slices.summary.items
    end
  end

  describe "the Gantt" do
    test "marks a blocked Work Item and the details open for the selected one", ctx do
      {order, runner} = started(ctx)
      child = child(runner, order.root_item_id)
      child_runner = runner(ctx, child.id)
      commit(child_runner, child.id)
      work(ctx, child_runner, child.id)

      {:ok, _} =
        Runtime.report_session(Scope.system(), child.id, %{
          "status" => "gave_up",
          "run" => 1,
          "reason" => "Station setup failed (exit status 7)."
        })

      settle(ctx)
      {:ok, slices} = Read.read(ctx.customer, order.id, child.id)

      assert slices.summary.phase.detail == "1 Work Item blocked"

      assert %{blocked?: true, blocks: [%{from: %DateTime{}, to: nil}]} =
               Enum.find(slices.gantt.work_items, &(&1.id == child.id))

      assert slices.gantt.selected_id == child.id
      assert slices.work_item
    end

    test "lists the root Work Item first", ctx do
      {order, runner} = started(ctx)
      child(runner, order.root_item_id)
      slices = read(ctx, order)

      assert [%{root?: true}, %{root?: false, title: "Check it"}] = slices.gantt.work_items
    end
  end
end
