defmodule MataraWeb.HomeLiveTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest

  describe "home" do
    test "offers a visitor to log in", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, ~p"/")

      assert props(view, "Home") == %{
               "signedIn" => false,
               "floorsHref" => "/floors",
               "ordersHref" => "/orders",
               "logInHref" => "/users/log-in"
             }
    end

    test "knows a signed-in user", %{conn: conn} do
      assert {:ok, view, _html} = live(log_in_user(conn, user_fixture()), ~p"/")

      assert %{"signedIn" => true} = props(view, "Home")
    end
  end

  defp props(view, name), do: LiveSvelte.Test.get_svelte(view, name: name).props
end
