defmodule MataraWeb.TopBarLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias MataraWeb.TopBarLive

  setup %{conn: conn} do
    owner = AcceptanceFixtures.user(:owner)

    %{conn: log_in_user(conn, owner), viewer: Accounts.scope_for_user(owner)}
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "AppTopBar").props

  defp top_bar(conn, section),
    do: live_isolated(conn, TopBarLive, session: %{"section" => section})

  test "a visitor has no account and no links" do
    {:ok, view, _html} = top_bar(build_conn(), "floors")

    assert props(view) == %{
             "links" => [],
             "email" => nil,
             "homeHref" => "/",
             "settingsHref" => "/users/settings",
             "logInHref" => "/users/log-in",
             "logOutAction" => "/users/log-out"
           }
  end

  test "marks the current section among the links beside the account", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "floors")

    assert %{"links" => [orders, floors], "email" => email} = props(view)
    assert %{"label" => "Work Orders", "href" => "/orders", "current" => false} = orders

    assert %{"label" => "Floors", "href" => "/floors", "current" => true} = floors

    assert email == ctx.viewer.user.email
  end

  test "marks no section for a page outside them", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "")

    refute Enum.any?(props(view)["links"], & &1["current"])
  end
end
