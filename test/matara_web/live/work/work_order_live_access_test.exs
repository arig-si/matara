defmodule MataraWeb.Work.WorkOrderLiveAccessTest do
  use MataraWeb.ConnCase, async: false

  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Repo
  alias Matara.Work.Evented

  setup do
    ctx = floor_with_stations()
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    work(ctx, runner, order.root_item_id)

    {:ok, ask} =
      Evented.post_ask(runner, order.root_item_id, %{"text" => "Which release?", "wait" => true})

    settle(ctx)
    Map.merge(ctx, %{order: order, ask: ask})
  end

  defp root_state(ctx) do
    {:ok, order} = Evented.get_work_order(ctx.customer, ctx.order.id)
    order.root_work_item.state
  end

  test "a member sees the actions and the Ask addressed to them", ctx do
    {:ok, view, _html} = live(log_in_user(ctx.conn, ctx.owner), ~p"/orders/#{ctx.order.id}")

    assert has_element?(view, "#work-order-cancel")
    assert has_element?(view, "#work-order-change-budget")
    assert has_element?(view, "#ask-#{ctx.ask.id}-form")
    assert page_title(view) =~ "Ship the page"
  end

  test "the top navigation shows its links for the signed-in person", ctx do
    {:ok, _view, html} = live(log_in_user(ctx.conn, ctx.owner), ~p"/orders/#{ctx.order.id}")

    assert html =~ ~s(href="/floors")
    assert html =~ ~s(href="/orders")
  end

  test "a person who is not a member sees no actions and is refused", ctx do
    viewer = AcceptanceFixtures.person(:viewer)
    {:ok, view, _html} = live(log_in_user(ctx.conn, viewer), ~p"/orders/#{ctx.order.id}")

    assert has_element?(view, "#work-order-summary", "Ship the page")
    refute has_element?(view, "#work-order-cancel")
    refute has_element?(view, "#work-order-change-budget")
    refute has_element?(view, "#work-order-needs-you")
    refute has_element?(view, "#ask-#{ctx.ask.id}-form")

    html = render_click(view, "start_cancel", %{})

    assert html =~ "you cannot act on it"
    refute has_element?(view, "#work-order-cancel-confirm")

    render_submit(view, "answer_ask", %{"ask_id" => ctx.ask.id, "answer" => "June 1."})
    render_submit(view, "cancel_work_order", %{"reason" => ""})

    assert root_state(ctx) == "in_work"
  end

  test "a member who is not asked does not get the Ask to answer", ctx do
    member = AcceptanceFixtures.person(:member)
    {:ok, view, _html} = live(log_in_user(ctx.conn, member), ~p"/orders/#{ctx.order.id}")

    assert has_element?(view, "#work-order-cancel")
    refute has_element?(view, "#ask-#{ctx.ask.id}-form")
  end

  test "an unknown Work Order is not found", ctx do
    conn = log_in_user(ctx.conn, ctx.owner)

    assert_error_sent 404, fn ->
      get(conn, ~p"/orders/wo_01m9akk320e18spq33fz75tev2")
    end
  end

  test "a malformed Work Order id is not found", ctx do
    conn = log_in_user(ctx.conn, ctx.owner)

    assert_error_sent 404, fn -> get(conn, ~p"/orders/not-an-order") end
  end

  test "a role lowered while the page is open takes effect on the next event", ctx do
    {:ok, view, _html} = live(log_in_user(ctx.conn, ctx.owner), ~p"/orders/#{ctx.order.id}")
    assert has_element?(view, "#work-order-cancel")

    ctx.owner |> Ecto.Changeset.change(role: :viewer) |> Repo.update!()

    html = render_click(view, "start_cancel", %{})

    assert html =~ "you cannot act on it"
    refute has_element?(view, "#work-order-cancel")
    refute has_element?(view, "#ask-#{ctx.ask.id}-form")
    assert root_state(ctx) == "in_work"
  end

  test "a signed-out visitor is sent to log in", ctx do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(ctx.conn, ~p"/orders/#{ctx.order.id}")
  end
end
