defmodule MataraWeb.Work.WorkOrderLiveTest do
  use MataraWeb.ConnCase, async: false

  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.Access.Scope
  alias Matara.Runtime
  alias Matara.Work

  setup %{conn: conn} do
    ctx = floor_with_stations()
    Map.put(ctx, :conn, log_in_user(conn, ctx.owner))
  end

  defp open(ctx, order, query \\ "") do
    settle(ctx)
    live(ctx.conn, ~p"/orders/#{order.id}" <> query)
  end

  defp ended_page(view) do
    refute has_element?(view, "#work-order-needs-you")
    refute has_element?(view, "#work-order-cancel")
    refute has_element?(view, "#work-order-change-budget")
    refute has_element?(view, ".gantt-now")
    refute has_element?(view, ".gantt-now-label")
    refute has_element?(view, ".gantt-strip-now")
    refute has_element?(view, ".gantt-phone-now")
    refute has_element?(view, "#work-order-gantt[data-running]")
    refute has_element?(view, "#work-order-steps", "→")
    refute has_element?(view, "#work-order-summary", "Over budget")
  end

  test "submitted", ctx do
    order = submit(ctx)
    {:ok, view, _html} = open(ctx, order)

    assert has_element?(view, "#work-order-summary", "Ship the page")
    assert has_element?(view, "#work-order-summary", "Build the page. · Revision 1")
    assert has_element?(view, "#work-order-summary", "submitted by")
    assert has_element?(view, "#work-order-summary", "Page Floor")
    assert has_element?(view, "#work-order-steps", "Submitted")
    assert has_element?(view, "#work-order-steps", "Committed")
    assert has_element?(view, "#work-order-steps", "step 1 of 5")
    assert has_element?(view, "#work-order-state", "Submitted for")
    assert has_element?(view, "#work-order-state", "Waiting for the builder to commit")
    assert has_element?(view, "[id^=work-order-budget-meter]")
    assert has_element?(view, "#work-order-budget", "$0.00")
    assert has_element?(view, "#work-order-budget", "of $1.00")
    assert has_element?(view, "#work-order-work-items", "0 of 1 done")
    assert has_element?(view, "#work-order-cancel")
    assert has_element?(view, "#work-order-change-budget")
    assert has_element?(view, "#work-order-request-text", "Build the page.")
    refute has_element?(view, "#work-order-needs-you")
    refute has_element?(view, "#work-order-gantt")
    refute has_element?(view, "#work-order-outcome")
  end

  test "pushed back", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)

    {:ok, _} =
      Work.act(runner, order.root_item_id, "push_back", %{"reasons" => "Which **one**?"})

    {:ok, view, _html} = open(ctx, order)

    assert has_element?(
             view,
             "#work-order-pushed-back",
             "Pushed back. The Floor needs more from you."
           )

    assert has_element?(view, "#work-order-pushed-back", "round 1 of")
    assert has_element?(view, "#work-order-pushed-back-text strong", "one")
    assert has_element?(view, "#work-order-steps", "Pushed back")
    assert has_element?(view, "#work-order-steps", "→ Committed")
    assert has_element?(view, "#work-order-steps", "step 2 of 6")
    assert has_element?(view, "#work-order-state", "Round 1 of")
    assert has_element?(view, "#work-order-state", "waiting for your amendment")
    assert has_element?(view, "#work-order-amend-title[value='Ship the page']")
    assert has_element?(view, "#work-order-gantt .gantt-bar-needs")
  end

  test "in work with an Ask", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    work(ctx, runner, order.root_item_id)

    {:ok, _ask} =
      Work.post_ask(runner, order.root_item_id, %{
        "text" => "Which **release**?",
        "wait" => true
      })

    {:ok, view, _html} = open(ctx, order)

    assert has_element?(view, "#work-order-steps", "→ Delivered")
    assert has_element?(view, "#work-order-steps", "step 3 of 5")
    assert has_element?(view, "#work-order-state", "In work for")
    assert has_element?(view, "#work-order-state", "1 Ask waiting for your answer")
    assert has_element?(view, "#work-order-work-items", "Now: Ship the page")
    assert has_element?(view, "#work-order-needs-you [id^='ask-']", "builder asks")
    assert has_element?(view, "#work-order-needs-you strong", "release")
    assert has_element?(view, "#work-order-needs-you", "Stopped until you answer")
    assert has_element?(view, "#work-order-gantt")
    assert has_element?(view, "#work-order-gantt[data-running]")
    assert has_element?(view, ".gantt-now")
  end

  test "paused out of budget", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    spend(runner, order.root_item_id, 1_010_000_000)
    {:ok, view, _html} = open(ctx, order)

    assert has_element?(view, "#work-order-out-of-budget", "Out of budget, work has stopped.")
    assert has_element?(view, "#work-order-out-of-budget", "$1.01")
    assert has_element?(view, "#work-order-steps", "Paused")
    assert has_element?(view, "#work-order-steps", "→ In work")
    assert has_element?(view, "#work-order-state", "Paused for")
    assert has_element?(view, "#work-order-state", "Out of budget")
    assert has_element?(view, "#work-order-budget", "Over budget")
    assert has_element?(view, "#work-order-budget-form")
  end

  test "a blocked Work Item", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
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

    {:ok, view, _html} = open(ctx, order, "?item=#{child.id}")

    assert has_element?(view, "#work-order-state", "1 Work Item blocked")
    assert has_element?(view, "#work-order-gantt", "Blocked")
    assert has_element?(view, "#work-order-work-item-panel", "Check it")
    assert has_element?(view, "#work-order-work-item-panel", "Station setup failed")
  end

  test "delivered, waiting for review", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    deliver(runner, order.root_item_id)
    {:ok, view, _html} = open(ctx, order)

    assert has_element?(view, "#work-order-review", "Delivered. Review the result.")
    assert has_element?(view, "#work-order-outcome", "Waiting for your review")
    assert has_element?(view, "#work-order-outcome", "It works.")
    assert has_element?(view, "#work-order-steps", "Delivered")
    assert has_element?(view, "#work-order-steps", "→ Accepted")
    assert has_element?(view, "#work-order-steps", "step 4 of 5")
    assert has_element?(view, "#work-order-state", "Waiting for your review")
    assert has_element?(view, "#work-order-accept-form")
    assert has_element?(view, "#work-order-reject-form")
  end

  test "rejected into a second attempt", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    deliver(runner, order.root_item_id, "First try.")

    {:ok, _} =
      Work.act(ctx.customer, order.root_item_id, "reject", %{"reason" => "Shorter please"})

    {:ok, view, _html} = open(ctx, order)

    refute has_element?(view, "#work-order-review")
    assert has_element?(view, "#work-order-rejected-1", "Shorter please")
    assert has_element?(view, "#work-order-rejected-1", "First try.")
    assert has_element?(view, "#work-order-state", "Second attempt")

    deliver(runner, order.root_item_id, "Second try.")
    {:ok, view, _html} = open(ctx, order)

    assert has_element?(view, "#work-order-review", "attempt 2")
    assert has_element?(view, "#work-order-rejected-1", "Shorter please")
    assert has_element?(view, "#work-order-outcome", "Second try.")
  end

  test "accepted", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    work(ctx, runner, order.root_item_id)
    deliver(runner, order.root_item_id)
    {:ok, _} = Work.act(ctx.customer, order.root_item_id, "accept", %{})
    {:ok, view, _html} = open(ctx, order)

    ended_page(view)
    assert has_element?(view, "#work-order-delivery", "Accepted")
    assert has_element?(view, "#work-order-steps", "Accepted")
    assert has_element?(view, "#work-order-steps", "step 5 of 5")
    refute has_element?(view, "#work-order-steps", "→")
    assert has_element?(view, "#work-order-state", "Accepted")
    assert has_element?(view, "#work-order-budget", "of $1.00")
    assert has_element?(view, "#work-order-work-items", "1 of 1 done")
    assert has_element?(view, "#work-order-gantt")
  end

  test "cancelled before any work", ctx do
    order = submit(ctx)

    {:ok, _} =
      Work.act(ctx.customer, order.root_item_id, "cancel", %{"reason" => "Not needed"})

    {:ok, view, _html} = open(ctx, order)

    ended_page(view)
    assert has_element?(view, "#work-order-outcome", "Not needed")
    assert has_element?(view, "#work-order-steps", "Cancelled")
    refute has_element?(view, "#work-order-steps", "step")
    assert has_element?(view, "#work-order-state", "Cancelled")
    refute has_element?(view, "#work-order-gantt")
  end

  test "cancelled with work under way, an Ask open and a Work Item running", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    child = child(runner, order.root_item_id)
    child_runner = runner(ctx, child.id)
    commit(child_runner, child.id)
    work(ctx, runner, order.root_item_id)
    work(ctx, child_runner, child.id)

    {:ok, _ask} =
      Work.post_ask(runner, order.root_item_id, %{"text" => "Which release?", "wait" => true})

    {:ok, _} = Work.act(ctx.customer, order.root_item_id, "cancel", %{})
    {:ok, view, _html} = open(ctx, order)

    ended_page(view)
    assert has_element?(view, "#work-order-outcome")
    assert has_element?(view, "#work-order-gantt")
  end

  test "cancelled while paused, in review and pushed back", ctx do
    paused = submit(ctx)
    runner = runner(ctx, paused.root_item_id)
    commit(runner, paused.root_item_id)
    spend(runner, paused.root_item_id, 1_010_000_000)
    {:ok, _} = Work.act(ctx.customer, paused.root_item_id, "cancel", %{})

    review = submit(ctx)
    runner = runner(ctx, review.root_item_id)
    commit(runner, review.root_item_id)
    deliver(runner, review.root_item_id)
    {:ok, _} = Work.act(ctx.customer, review.root_item_id, "cancel", %{})

    pushed = submit(ctx)
    runner = runner(ctx, pushed.root_item_id)
    {:ok, _} = Work.act(runner, pushed.root_item_id, "push_back", %{"reasons" => "Why?"})
    {:ok, _} = Work.act(ctx.customer, pushed.root_item_id, "cancel", %{})

    for order <- [paused, review, pushed] do
      {:ok, view, _html} = open(ctx, order)
      ended_page(view)
      refute has_element?(view, "#work-order-summary", "Over budget")
    end
  end

  test "cancelled with a blocked Work Item", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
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

    {:ok, _} = Work.act(ctx.customer, order.root_item_id, "cancel", %{})
    {:ok, view, _html} = open(ctx, order, "?item=#{child.id}")

    ended_page(view)
    refute has_element?(view, "#work-order-state", "blocked")
    refute has_element?(view, "#work-order-gantt", "Blocked")
  end
end
