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

  defp labels(progress), do: Enum.map(progress, &{&1.label, &1.status})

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

      assert labels(slices.summary.progress) == [
               {"Submitted", :done},
               {"Committed", :current},
               {"In work", :todo},
               {"Delivered", :todo},
               {"Accepted", :todo}
             ]

      assert [%{text: submitted}, %{text: "Waiting for the builder to commit"} | _] =
               slices.summary.progress

      assert submitted =~ "$1.00"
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

      assert labels(slices.summary.progress) == [
               {"Submitted", :done},
               {"Committed", :done},
               {"In work", :current},
               {"Delivered", :todo},
               {"Accepted", :todo}
             ]

      assert slices.gantt.shown?
      assert %DateTime{} = slices.gantt.now
      assert slices.gantt.ended_at == nil
    end

    test "counts Work Items in work and done in the current step", ctx do
      {order, runner} = started(ctx)
      child = child(runner, order.root_item_id)
      child_runner = runner(ctx, child.id)
      commit(child_runner, child.id)
      work(ctx, child_runner, child.id)

      assert [_, _, %{text: "0 of 1 Work Item done, 1 in work"} | _] =
               read(ctx, order).summary.progress
    end

    test "an open Ask is a card that stops the Work Item it blocks and marks the step", ctx do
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

      assert [
               _,
               _,
               %{mark: "2 Asks waiting for your answer", mark_href: "#work-order-needs-you"} | _
             ] =
               slices.summary.progress
    end
  end

  describe "a paused Work Order" do
    test "stops the step and asks for budget", ctx do
      {order, runner} = started(ctx)
      spend(runner, order.root_item_id, 1_010_000_000)
      slices = read(ctx, order)

      assert {"In work", :stopped} in labels(slices.summary.progress)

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
    test "adds a stopped step and offers the amendment", ctx do
      order = submit(ctx)
      runner = runner(ctx, order.root_item_id)

      {:ok, _} =
        Evented.act(runner, order.root_item_id, "push_back", %{"reasons" => "Which one?"})

      slices = read(ctx, order)

      assert labels(slices.summary.progress) == [
               {"Submitted", :done},
               {"Pushed back", :stopped},
               {"Committed", :todo},
               {"In work", :todo},
               {"Delivered", :todo},
               {"Accepted", :todo}
             ]

      assert %{text: "Which one?", round: 1, title: "Ship the page", request: "Build the page."} =
               slices.needs_you.pushed_back

      assert slices.summary.pushed_back_waiting_seconds >= 0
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

      assert {"Delivered", :current} in labels(slices.summary.progress)
      assert slices.summary.review_waiting_seconds >= 0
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
      assert [_, _, %{text: "Second attempt"} | _] = slices.summary.progress

      deliver(runner, order.root_item_id, "Second try.")
      slices = read(ctx, order)

      assert %{attempt: 2} = slices.needs_you.delivery

      assert %{label: "Delivered", status: :current, edge: "round 2"} =
               Enum.at(slices.summary.progress, 3)

      assert length(slices.outcome.rejected) == 1
    end
  end

  describe "an ended Work Order" do
    test "accepted: all steps done, totals, no counters, nothing needs the customer", ctx do
      {order, runner} = started(ctx)
      deliver(runner, order.root_item_id, "All done.")
      {:ok, _} = Evented.act(ctx.customer, order.root_item_id, "accept", %{})
      slices = read(ctx, order)

      assert Enum.all?(slices.summary.progress, &(&1.status == :done))
      assert %DateTime{} = slices.summary.ended_at
      assert slices.summary.review_waiting_seconds == nil
      assert slices.summary.pushed_back_waiting_seconds == nil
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

      assert labels(slices.summary.progress) == [{"Submitted", :done}, {"Cancelled", :stopped}]
      assert %{status: :cancelled, cancel_reason: "Not needed"} = slices.outcome
      assert slices.needs_you.asks == []
      assert slices.gantt.now == nil
      assert slices.summary.held_count == 0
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

      assert slices.summary.held_count == 1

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
