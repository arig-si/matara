defmodule MataraWeb.Dev.PropsDiffTest do
  use MataraWeb.ConnCase, async: false

  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.Access.Scope
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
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
    before = SvelteClient.watch(view, "Orders")
    assert [%{"title" => "Plain"}, %{"title" => "Waits for approval"}] = before["orders"]

    {:ok, _} = Work.act(ctx.customer, plain.root_item_id, "cancel", %{})
    settle(ctx)

    patched = SvelteClient.patch(before, view)

    assert [
             %{"id" => first, "title" => "Waits for approval", "section" => "other-open"},
             %{"title" => "Plain", "section" => "ended", "state" => "cancelled"}
           ] = patched["orders"]

    assert first == waiting.id
    assert patched == mounted(ctx, ~p"/dev/orders", "Orders")
  end

  test "a change to a Work Order reaches its page as a patch", ctx do
    order = submit(ctx)
    settle(ctx)

    {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders/#{order.id}")
    before = SvelteClient.watch(view, "OrderSummary")
    assert before["order"]["actionable"]

    {:ok, _} = Work.act(ctx.customer, order.root_item_id, "cancel", %{})
    settle(ctx)

    patched = SvelteClient.patch(before, view)
    assert patched["order"]["step"]["current"] == "Cancelled"
    refute patched["order"]["actionable"]
    assert patched == mounted(ctx, ~p"/dev/orders/#{order.id}", "OrderSummary")
  end

  test "a timeline that ends reaches the Work Order page as a patch", ctx do
    order = submit(ctx)
    runner = runner(ctx, order.root_item_id)
    commit(runner, order.root_item_id)
    work(ctx, runner, order.root_item_id)

    {:ok, _} =
      Runtime.report_session(Scope.system(), order.root_item_id, %{
        "status" => "gave_up",
        "run" => 1,
        "reason" => "Station setup failed."
      })

    settle(ctx)

    {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders/#{order.id}")
    before = SvelteClient.watch(view, "OrderSummary")
    assert [%{"endedAt" => nil}] = before["timeline"]["items"]

    {:ok, _} = Work.act(ctx.customer, order.root_item_id, "cancel", %{})
    settle(ctx)

    patched = SvelteClient.patch(before, view)
    assert [%{"endedAt" => ended_at}] = patched["timeline"]["items"]
    assert is_integer(ended_at)
    assert patched == mounted(ctx, ~p"/dev/orders/#{order.id}", "OrderSummary")
  end

  test "a renamed Floor reaches its page as a patch", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors/#{ctx.floor.id}")
    before = SvelteClient.watch(view, "FloorSummary")

    {:ok, _} = CrossContext.update_floor(ctx.customer, ctx.floor, %{"name" => "Renamed"})

    patched = SvelteClient.patch(before, view)
    assert patched["floor"]["name"] == "Renamed"
    assert patched == mounted(ctx, ~p"/dev/floors/#{ctx.floor.id}", "FloorSummary")
  end

  test "a new Station group reaches the Floor page as a patch", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors/#{ctx.floor.id}")
    before = SvelteClient.watch(view, "FloorSummary")

    id = ctx.floor.default_revision_id
    {:ok, %{data: [top]}} = Revisions.list_groups(ctx.customer, id, %{})

    {:ok, group} =
      ByID.create_group(ctx.customer, id, %{"name" => "late", "parent_group_id" => top.id})

    {:ok, _} =
      ByID.create_station(ctx.customer, id, %{"group_id" => group.id, "name" => "latecomer"})

    patched = SvelteClient.patch(before, view)

    assert [%{"group" => %{"name" => "late", "root" => %{"label" => "latecomer"}}}] =
             Enum.filter(patched["revision"]["shape"]["sends"], & &1["group"])

    assert patched == mounted(ctx, ~p"/dev/floors/#{ctx.floor.id}", "FloorSummary")
  end

  defp mounted(ctx, path, name) do
    {:ok, view, _html} = live(ctx.conn, path)
    LiveSvelte.Test.get_svelte(view, name: name).props
  end
end
