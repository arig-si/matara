defmodule MataraWeb.Ducktory.PlaygroundLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias MataraWeb.Ducktory.PlaygroundLive

  test "completing and cancelling update the work orders the component receives", %{conn: conn} do
    {:ok, view, _html} = live_isolated(conn, PlaygroundLive)

    render_hook(view, "complete", %{"id" => "WO-1042"})
    render_hook(view, "cancel", %{"id" => "WO-1043"})

    assert %{events: ["cancel WO-1043", "complete WO-1042"], work_orders: orders} =
             :sys.get_state(view.pid).socket.assigns

    assert %{"WO-1042" => "done", "WO-1043" => "cancelled"} =
             Map.new(orders, &{&1.id, &1.status})
  end
end
