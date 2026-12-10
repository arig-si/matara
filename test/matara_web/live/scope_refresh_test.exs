defmodule MataraWeb.ScopeRefreshTest do
  use MataraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Repo

  test "an open LiveView sends a removed user to log in on the next event", %{conn: conn} do
    user = AcceptanceFixtures.user(:member)
    {:ok, view, _html} = live(log_in_user(conn, user), ~p"/orders")

    Repo.delete!(user)

    assert {:error, {:redirect, %{to: "/users/log-in"}}} = render_click(view, "more", %{})
  end

  test "an open LiveView sends a removed user to log in on the next message", %{conn: conn} do
    user = AcceptanceFixtures.user(:member)
    {:ok, view, _html} = live(log_in_user(conn, user), ~p"/orders")

    Repo.delete!(user)
    send(view.pid, :work_orders_changed)

    assert_redirect(view, "/users/log-in")
  end
end
