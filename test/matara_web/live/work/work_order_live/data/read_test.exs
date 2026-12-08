defmodule MataraWeb.Work.WorkOrderLive.Data.ReadTest do
  use Matara.DataCase, async: false

  import Matara.WorkOrderPageFixtures

  alias Matara.Work.Evented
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

      assert %{state: "in_handoff", label: "Waiting for the builder to commit", next: "In work"} =
               slices.summary.state_line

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

      assert %{state: "in_work", label: "In work", next: "Delivered", note: nil} =
               slices.summary.state_line

      assert %{total: 1, done: 0, now: [{"working", 1}]} = slices.summary.items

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

      assert %{total: 2, done: 0, now: [{"working", 2}]} = read(ctx, order).summary.items
    end

    test "an open Ask is a card that stops the Work Item it blocks", ctx do
      {order, runner} = started(ctx)

      {:ok, _} =
        Evented.post_ask(runner, order.root_item_id, %{"text" => "Which release?", "wait" => true})

      {:ok, _} =
        Evented.post_ask(runner, order.root_item_id, %{"text" => "Any colors?", "wait" => false})

      slices = read(ctx, order)

      assert [
               %{text: "Which release?", stopped_title: "Ship the page"},
               %{text: "Any colors?"} | _
             ] =
               slices.needs_you.asks

      assert {"waiting for you", 1} in slices.summary.items.now
    end
  end

  describe "a paused Work Order" do
    test "says it is paused and asks for budget", ctx do
      {order, runner} = started(ctx)
      spend(runner, order.root_item_id, 1_010_000_000)
      slices = read(ctx, order)

      assert %{state: "paused", note: "out of budget", next: "In work"} =
               slices.summary.state_line

      assert %{now: [{"paused", 1}]} = slices.summary.items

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
        Evented.act(runner, order.root_item_id, "push_back", %{"reasons" => "Which one?"})

      slices = read(ctx, order)

      assert %{
               state: "pushed_back",
               label: "Pushed back",
               note: "round 1 of" <> _,
               next: "Committed"
             } = slices.summary.state_line

      assert %{text: "Which one?", round: 1, title: "Ship the page", request: "Build the page."} =
               slices.needs_you.pushed_back

      assert %{now: [{"waiting for you", 1}]} = slices.summary.items
    end

    test "has nothing to answer once the amendment is sent", ctx do
      order = submit(ctx)
      runner = runner(ctx, order.root_item_id)

      {:ok, _} =
        Evented.act(runner, order.root_item_id, "push_back", %{"reasons" => "Which one?"})

      {:ok, _} = Evented.act(ctx.customer, order.root_item_id, "amend", %{"reply" => "This one."})

      assert read(ctx, order).needs_you.pushed_back == nil
    end
  end

  describe "a delivered Work Order" do
    test "is waiting for review", ctx do
      {order, runner} = started(ctx)
      deliver(runner, order.root_item_id, "All done.")
      slices = read(ctx, order)

      assert %{state: "in_review", label: "Delivered", next: "Accepted"} =
               slices.summary.state_line

      assert %{now: [{"waiting for you", 1}]} = slices.summary.items
      assert %{result: "All done.", attempt: 1} = slices.needs_you.delivery
      assert %{status: :delivered, result: "All done.", decided_at: nil} = slices.outcome
    end

    test "rejected, it starts a second attempt and keeps the first", ctx do
      {order, runner} = started(ctx)
      deliver(runner, order.root_item_id, "First try.")
      {:ok, _} = Evented.act(ctx.customer, order.root_item_id, "reject", %{"reason" => "Shorter"})
      slices = read(ctx, order)

      assert slices.needs_you.delivery == nil
      assert [%{attempt: 1, decision: %{kind: :rejected}}] = slices.outcome.rejected
      assert %{state: "in_work", note: "second attempt"} = slices.summary.state_line

      deliver(runner, order.root_item_id, "Second try.")
      slices = read(ctx, order)

      assert %{attempt: 2} = slices.needs_you.delivery

      assert %{label: "Delivered", next: "Accepted"} = slices.summary.state_line

      assert length(slices.outcome.rejected) == 1
    end
  end

  describe "an ended Work Order" do
    test "accepted: all steps done, totals, no counters, nothing needs the customer", ctx do
      {order, runner} = started(ctx)
      deliver(runner, order.root_item_id, "All done.")
      {:ok, _} = Evented.act(ctx.customer, order.root_item_id, "accept", %{})
      slices = read(ctx, order)

      assert %{state: "accepted", label: "Accepted", next: nil, duration: nil, at: at} =
               slices.summary.state_line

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
        Evented.post_ask(runner, order.root_item_id, %{"text" => "Which release?", "wait" => true})

      {:ok, _} =
        Evented.act(ctx.customer, order.root_item_id, "cancel", %{"reason" => "Not needed"})

      slices = read(ctx, order)

      assert %{state: "cancelled", label: "Cancelled", next: nil} = slices.summary.state_line
      assert %{status: :cancelled, cancel_reason: "Not needed"} = slices.outcome
      assert slices.needs_you.asks == []
      assert slices.gantt.now == nil
      assert %{now: []} = slices.summary.items
    end
  end

  describe "the Gantt" do
    test "marks a held Work Item and the details open for the selected one", ctx do
      {order, runner} = started(ctx)
      child = child(runner, order.root_item_id)
      child_runner = runner(ctx, child.id)
      commit(child_runner, child.id)
      work(ctx, child_runner, child.id)

      {:ok, _} =
        Evented.report_session(child_runner, child.id, %{
          "status" => "gave_up",
          "run" => 1,
          "reason" => "Station setup failed (exit status 7)."
        })

      settle(ctx)
      {:ok, slices} = Read.read(ctx.customer, order.id, child.id)

      assert %{now: now} = slices.summary.items
      assert {"on hold", 1} in now

      assert %{on_hold?: true, holds: [%{from: %DateTime{}, to: nil}]} =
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
