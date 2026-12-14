defmodule MataraWeb.UserLive.ConfirmationTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Matara.Accounts.UserToken
  alias Matara.Repo

  describe "log in confirmation" do
    test "greets the user the link was sent to", %{conn: conn} do
      user = user_fixture()
      token = link_token(user)

      assert {:ok, view, _html} = live(conn, ~p"/users/log-in/#{token}")

      assert props(view, "LogInConfirmation") == %{
               "email" => user.email,
               "token" => token,
               "confirmed" => true,
               "signedIn" => false,
               "logInAction" => "/users/log-in"
             }
    end

    test "tells a user who has not confirmed yet apart", %{conn: conn} do
      {:ok, user} = Repo.update(Ecto.Changeset.change(user_fixture(), confirmed_at: nil))

      assert {:ok, view, _html} = live(conn, ~p"/users/log-in/#{link_token(user)}")

      assert %{"confirmed" => false} = props(view, "LogInConfirmation")
    end

    test "sends a bad link back to log in", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/users/log-in", flash: flash}}} =
               live(conn, ~p"/users/log-in/nothing")

      assert flash["error"] == "Magic link is invalid or it has expired."
    end
  end

  defp link_token(user) do
    {encoded, token} = UserToken.build_email_token(user, "login")
    Repo.insert!(token)
    encoded
  end

  defp props(view, name), do: LiveSvelte.Test.get_svelte(view, name: name).props
end
