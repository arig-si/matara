defmodule MataraWeb.TopBarLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias MataraWeb.TopBarLive

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "AppTopBar").props

  test "a visitor has no account and nothing needing them", %{conn: conn} do
    {:ok, view, _html} =
      live_isolated(conn, TopBarLive, session: %{"section" => "floors"})

    assert props(view) == %{"section" => "floors", "needsYou" => 0, "email" => nil}
  end

  describe "when logged in" do
    setup :register_and_log_in_user

    test "shows the account, and ignores a section it does not know", %{conn: conn, user: user} do
      {:ok, view, _html} =
        live_isolated(conn, TopBarLive, session: %{"section" => "elsewhere"})

      assert props(view) == %{"section" => nil, "needsYou" => 0, "email" => user.email}
    end
  end
end
