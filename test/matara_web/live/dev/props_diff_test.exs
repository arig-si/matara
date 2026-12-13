defmodule MataraWeb.Dev.PropsDiffTest do
  use MataraWeb.ConnCase, async: false

  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.CrossContext
  alias Matara.Work
  alias MataraWeb.SvelteClient

  setup %{conn: conn} do
    previous = Application.get_env(:live_svelte, :enable_props_diff)
    Application.put_env(:live_svelte, :enable_props_diff, true)
    on_exit(fn -> Application.put_env(:live_svelte, :enable_props_diff, previous) end)

    ctx = floor_with_stations()
    Map.put(ctx, :conn, log_in_user(conn, ctx.owner))
  end

  test "a row that moves between sections reaches the list as a patch", ctx do
    waiting = submit(ctx, %{"title" => "Waits for approval"})
    plain = submit(ctx, %{"title" => "Plain"})
    settle(ctx)

    {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders")
    before = SvelteClient.props(view, "Orders")
    assert [%{"title" => "Plain"}, %{"title" => "Waits for approval"}] = before["orders"]

    {:ok, _} = Work.act(ctx.customer, plain.root_item_id, "cancel", %{})
    settle(ctx)

    refute SvelteClient.diff(view, "Orders") == []

    assert [
             %{"id" => first, "title" => "Waits for approval", "section" => "other-open"},
             %{"title" => "Plain", "section" => "ended", "state" => "cancelled"}
           ] = SvelteClient.patch(before, view, "Orders")["orders"]

    assert first == waiting.id
  end

  test "a change to a Work Order reaches its page as a patch", ctx do
    order = submit(ctx)
    settle(ctx)

    {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders/#{order.id}")
    before = SvelteClient.props(view, "OrderSummary")
    assert before["order"]["actionable"]

    {:ok, _} = Work.act(ctx.customer, order.root_item_id, "cancel", %{})
    settle(ctx)

    after_patch = SvelteClient.patch(before, view, "OrderSummary")
    assert after_patch["order"]["step"]["current"] == "Cancelled"
    refute after_patch["order"]["actionable"]
    assert after_patch["order"]["title"] == before["order"]["title"]
  end

  test "a renamed Floor reaches its page as a patch", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors/#{ctx.floor.id}")
    before = SvelteClient.props(view, "FloorSummary")

    {:ok, _} = CrossContext.update_floor(ctx.customer, ctx.floor, %{"name" => "Renamed"})

    assert SvelteClient.patch(before, view, "FloorSummary")["floor"]["name"] == "Renamed"
  end
end
