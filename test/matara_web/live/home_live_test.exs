defmodule MataraWeb.HomeLiveTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest

  describe "home" do
    test "sends a visitor to log in", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/")
    end

    test "keeps the log out notice on the way there", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> delete(~p"/users/log-out")
      assert redirected_to(conn) == ~p"/"

      conn = get(recycle(conn), ~p"/")
      assert redirected_to(conn) == ~p"/users/log-in"

      assert {:ok, view, _html} = live(recycle(conn), ~p"/users/log-in")

      assert %{"info" => "Logged out successfully."} =
               LiveSvelte.Test.get_svelte(view, name: "PageNotices").props["flash"]
    end

    test "links a signed-in user to Floors and Work Orders", %{conn: conn} do
      assert {:ok, view, _html} = live(log_in_user(conn, user_fixture()), ~p"/")

      assert LiveSvelte.Test.get_svelte(view, name: "Home").props == %{
               "floorsHref" => "/floors",
               "ordersHref" => "/orders"
             }
    end
  end
end
