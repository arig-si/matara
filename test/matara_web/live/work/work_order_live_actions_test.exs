defmodule MataraWeb.Work.WorkOrderLiveActionsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.Work.Evented

  setup %{conn: conn} do
    ctx = floor_with_stations()
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    Map.merge(ctx, %{conn: log_in_user(conn, ctx.owner), order: order, runner: runner})
  end

  defp open(ctx) do
    settle(ctx)
    {:ok, view, _html} = live(ctx.conn, "/dev/work-orders/#{ctx.order.id}")
    view
  end

  defp synced(view, ctx) do
    settle(ctx)
    render(view)
    view
  end

  defp root(ctx) do
    {:ok, order} = Evented.get_work_order(ctx.customer, ctx.order.id)
    order.root_work_item
  end

  defp budget(ctx), do: root(ctx).budget_nano
  defp state(ctx), do: root(ctx).state

  describe "answer an Ask" do
    setup ctx do
      commit(ctx.runner, ctx.order.root_item_id)
      work(ctx, ctx.runner, ctx.order.root_item_id)

      {:ok, ask} =
        Evented.post_ask(ctx.runner, ctx.order.root_item_id, %{
          "text" => "Which release?",
          "wait" => true
        })

      %{ask: ask}
    end

    test "an empty answer is refused and a draft is kept", ctx do
      view = open(ctx)
      form = form(view, "#ask-#{ctx.ask.id}-form")

      render_submit(form, %{"answer" => "  "})
      assert has_element?(view, "#ask-#{ctx.ask.id}-error", "Write an answer")

      render_change(form, %{"answer" => "Draft"})
      assert has_element?(view, "#ask-#{ctx.ask.id}-answer", "Draft")
      refute has_element?(view, "#ask-#{ctx.ask.id}-error")
    end

    test "the answer goes to the Floor and stays on the card", ctx do
      view = open(ctx)

      view |> form("#ask-#{ctx.ask.id}-form", %{"answer" => "June 1."}) |> render_submit()

      assert has_element?(view, "#ask-#{ctx.ask.id}-answer-text", "June 1.")
      refute has_element?(view, "#ask-#{ctx.ask.id}-form")

      assert {:ok, %{data: asks}} = Evented.list_asks(ctx.customer, ctx.order.id, %{})
      assert [%{answer_text: %{body: "June 1."}}] = Enum.filter(asks, &(&1.id == ctx.ask.id))

      assert {:ok, %{data: []}} =
               Evented.list_addressed_open_asks(ctx.customer, ctx.order.id, %{})
    end
  end

  describe "change the budget from the summary" do
    setup ctx do
      commit(ctx.runner, ctx.order.root_item_id)
      spend(ctx.runner, ctx.order.root_item_id, 300_000_000)
    end

    test "the card opens, is kept closed, and does not open on an ended Work Order", ctx do
      view = open(ctx)

      refute has_element?(view, "#work-order-change-budget-card")
      view |> element("#work-order-change-budget") |> render_click()
      assert has_element?(view, "#work-order-change-budget-card", "$0.30")
      assert has_element?(view, "#work-order-needs-you")

      view |> element("#work-order-change-budget-keep") |> render_click()
      refute has_element?(view, "#work-order-change-budget-card")
      refute has_element?(view, "#work-order-needs-you")
      assert budget(ctx) == 1_000_000_000
    end

    test "a new budget at or below what is spent is refused", ctx do
      view = open(ctx)
      view |> element("#work-order-change-budget") |> render_click()

      view |> form("#work-order-budget-form", %{"budget" => "0.30"}) |> render_submit()
      assert has_element?(view, "#work-order-budget-error", "must be above $0.30")
      assert has_element?(view, "#work-order-new-budget[value='0.30']")

      view |> form("#work-order-budget-form", %{"budget" => "many"}) |> render_submit()
      assert has_element?(view, "#work-order-budget-error")
      assert budget(ctx) == 1_000_000_000
    end

    test "a higher budget is set through Work as the submitter", ctx do
      view = open(ctx)
      view |> element("#work-order-change-budget") |> render_click()
      view |> form("#work-order-budget-form", %{"budget" => "5"}) |> render_submit()

      assert budget(ctx) == 5_000_000_000
      refute has_element?(view, "#work-order-change-budget-card")
      assert has_element?(view, "#work-order-summary", "of $5.00")
    end

    test "a lower budget above what is spent is set too", ctx do
      view = open(ctx)
      view |> element("#work-order-change-budget") |> render_click()
      view |> form("#work-order-budget-form", %{"budget" => "0.50"}) |> render_submit()

      assert budget(ctx) == 500_000_000
      assert has_element?(view, "#work-order-summary", "of $0.50")
    end

    test "an ended Work Order has no button and ignores the event", ctx do
      {:ok, _} = Evented.act(ctx.customer, ctx.order.root_item_id, "cancel", %{})
      view = open(ctx)

      refute has_element?(view, "#work-order-change-budget")
      render_click(view, "start_change_budget", %{})
      refute has_element?(view, "#work-order-change-budget-card")

      render_submit(view, "raise_budget", %{"budget" => "9"})
      assert budget(ctx) == 1_000_000_000
    end
  end

  describe "raise the budget when out of budget" do
    setup ctx do
      commit(ctx.runner, ctx.order.root_item_id)
      spend(ctx.runner, ctx.order.root_item_id, 1_010_000_000)
    end

    test "the card refuses a budget not above the spend and resumes the work with a higher one",
         ctx do
      view = open(ctx)

      view |> form("#work-order-budget-form", %{"budget" => "1.00"}) |> render_change()
      assert has_element?(view, "#work-order-new-budget[value='1.00']")

      view |> form("#work-order-budget-form", %{"budget" => "1.00"}) |> render_submit()
      assert has_element?(view, "#work-order-budget-error", "must be above $1.01")
      assert state(ctx) == "paused"

      view |> form("#work-order-budget-form", %{"budget" => "5"}) |> render_submit()
      refute has_element?(view, "#work-order-out-of-budget")
      assert budget(ctx) == 5_000_000_000
      assert state(ctx) == "in_work"
    end

    test "the summary button focuses the card's form instead of opening a second one", ctx do
      view = open(ctx)

      assert has_element?(view, "#work-order-change-budget[phx-click*='focus']")
      refute has_element?(view, "#work-order-change-budget-card")
      assert has_element?(view, "#work-order-out-of-budget")
      assert has_element?(view, "#work-order-budget-form", "Raise budget")
    end
  end

  describe "amend a pushed back request" do
    setup ctx do
      {:ok, _} =
        Evented.act(ctx.runner, ctx.order.root_item_id, "push_back", %{"reasons" => "Which one?"})

      :ok
    end

    test "a reply is required and drafts are kept", ctx do
      view = open(ctx)

      view |> form("#work-order-amend-form", %{"reply" => "  "}) |> render_submit()
      assert has_element?(view, "#work-order-amend-error", "Write a reply")

      view |> form("#work-order-amend-form", %{"reply" => "Draft"}) |> render_change()
      assert has_element?(view, "#work-order-amend-reply", "Draft")
      refute has_element?(view, "#work-order-amend-error")
    end

    test "the reply and the edited request go back to the Floor", ctx do
      view = open(ctx)

      view
      |> form("#work-order-amend-form", %{
        "reply" => "The new one.",
        "title" => "Ship the page v2",
        "request" => "Build the new page."
      })
      |> render_submit()

      synced(view, ctx)
      refute has_element?(view, "#work-order-pushed-back")
      assert has_element?(view, "#work-order-summary", "Ship the page v2")
      assert has_element?(view, "#work-order-request-text", "new page")
      assert has_element?(view, "#work-order-round-1-reply-text", "The new one.")
      assert root(ctx).title == "Ship the page v2"
    end

    test "a reply alone keeps the title and the request", ctx do
      view = open(ctx)

      view |> form("#work-order-amend-form", %{"reply" => "The new one."}) |> render_submit()

      refute has_element?(view, "#work-order-pushed-back")
      assert has_element?(view, "#work-order-summary", "Ship the page")
      assert has_element?(view, "#work-order-request-text", "Build the page.")
    end
  end

  describe "review a delivery" do
    setup ctx do
      commit(ctx.runner, ctx.order.root_item_id)
      deliver(ctx.runner, ctx.order.root_item_id, "First try.")
    end

    test "Accept ends the Work Order as accepted", ctx do
      view = open(ctx)

      view |> element("#work-order-accept-form") |> render_submit()

      refute has_element?(view, "#work-order-review")
      assert has_element?(view, "#work-order-delivery", "Accepted")
      assert state(ctx) == "accepted"
    end

    test "Reject needs a reason, keeps a draft and sends the Work Order back", ctx do
      view = open(ctx)

      view |> form("#work-order-reject-form", %{"reason" => "   "}) |> render_submit()
      assert has_element?(view, "#work-order-reject-error", "Say what should change")
      assert state(ctx) == "in_review"

      view |> form("#work-order-reject-form", %{"reason" => "Shorter"}) |> render_change()
      assert has_element?(view, "#work-order-reject-reason", "Shorter")

      view |> form("#work-order-reject-form", %{"reason" => "Shorter please"}) |> render_submit()
      synced(view, ctx)

      refute has_element?(view, "#work-order-review")
      assert has_element?(view, "#work-order-rejected-1", "Shorter please")
      assert has_element?(view, "#work-order-state-line", "second attempt")
      assert state(ctx) == "in_work"
    end
  end

  describe "cancel" do
    test "the confirmation can be kept away", ctx do
      view = open(ctx)

      view |> element("#work-order-cancel") |> render_click()
      assert has_element?(view, "#work-order-cancel-confirm", "Cancel this Work Order?")

      view |> form("#work-order-cancel-form", %{"reason" => "Maybe"}) |> render_change()
      assert has_element?(view, "#work-order-cancel-reason", "Maybe")

      view |> element("#work-order-cancel-keep") |> render_click()
      refute has_element?(view, "#work-order-cancel-confirm")
      assert state(ctx) == "in_handoff"
    end

    test "with a reason, the Work Order ends as cancelled", ctx do
      view = open(ctx)

      view |> element("#work-order-cancel") |> render_click()
      view |> form("#work-order-cancel-form", %{"reason" => "Not needed"}) |> render_submit()
      synced(view, ctx)

      refute has_element?(view, "#work-order-cancel-confirm")
      refute has_element?(view, "#work-order-cancel")
      assert has_element?(view, "#work-order-outcome", "Not needed")
      assert state(ctx) == "cancelled"
    end

    test "without a reason", ctx do
      view = open(ctx)

      view |> element("#work-order-cancel") |> render_click()
      view |> form("#work-order-cancel-form", %{"reason" => ""}) |> render_submit()

      assert has_element?(view, "#work-order-outcome")
      assert state(ctx) == "cancelled"
    end

    test "from the out of budget card", ctx do
      commit(ctx.runner, ctx.order.root_item_id)
      spend(ctx.runner, ctx.order.root_item_id, 1_010_000_000)
      view = open(ctx)

      view |> element("#work-order-budget-cancel") |> render_click()
      view |> form("#work-order-cancel-form", %{"reason" => ""}) |> render_submit()

      refute has_element?(view, "#work-order-out-of-budget")
      assert state(ctx) == "cancelled"
    end

    test "an ended Work Order ignores the event", ctx do
      {:ok, _} = Evented.act(ctx.customer, ctx.order.root_item_id, "cancel", %{})
      view = open(ctx)

      render_click(view, "start_cancel", %{})
      refute has_element?(view, "#work-order-cancel-confirm")
    end
  end
end
