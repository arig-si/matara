defmodule MataraWeb.ScopeRefreshTest do
  use MataraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Matara.{AcceptanceFixtures, Repo}

  test "an open LiveView sends a removed person to log in on the next event", %{conn: conn} do
    person = AcceptanceFixtures.person(:member)
    {:ok, view, _html} = live(log_in_user(conn, person), ~p"/orders")

    Repo.delete!(person)

    assert {:error, {:redirect, %{to: "/users/log-in"}}} = render_click(view, "more", %{})
  end

  test "an open LiveView sends a removed person to log in on the next message", %{conn: conn} do
    person = AcceptanceFixtures.person(:member)
    {:ok, view, _html} = live(log_in_user(conn, person), ~p"/orders")

    Repo.delete!(person)
    send(view.pid, :work_orders_changed)

    assert_redirect(view, "/users/log-in")
  end
end
