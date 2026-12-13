defmodule MataraWeb.PlaygroundLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  defp props(view, name \\ "Playground"), do: LiveSvelte.Test.get_svelte(view, name: name).props

  defp ids(view, rows), do: Enum.map(props(view)[rows], & &1["id"])

  test "load more reads the next page until there is none", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground?tab=views&page=orders")

    assert length(props(view)["orders"]) == 6
    assert props(view)["more"]

    render_hook(view, "more", %{})

    assert length(props(view)["orders"]) == 9
    refute props(view)["more"]
  end

  test "the URL picks the view and its state", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground?tab=views&page=floors")

    assert [%{"name" => "Census", "href" => href} | _] = props(view)["floors"]
    assert href == "/dev/playground?opened=floor-1&page=floors&tab=views"

    render_patch(view, href)
    assert props(view)["opened"] == "floor-1"

    render_patch(view, "/dev/playground?tab=views&page=floors&state=empty")
    assert %{"floors" => [], "more" => false, "empty" => true} = props(view)
  end

  test "a change that moves rows keeps the same rows", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground?tab=views")
    render_hook(view, "more", %{})
    before = ids(view, "orders")

    render_hook(view, "reorder", %{})

    assert ids(view, "orders") == Enum.reverse(before)
  end

  test "a flash reaches the notices component", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground?tab=views")

    render_hook(view, "flash", %{"kind" => "error"})

    assert props(view, "PageNotices")["flash"] == %{"error" => "The pond is closed."}
  end
end
