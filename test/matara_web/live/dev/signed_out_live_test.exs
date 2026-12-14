defmodule MataraWeb.Dev.SignedOutLiveTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias Matara.Accounts.UserToken
  alias Matara.Repo

  describe "home" do
    test "offers a visitor to log in", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, ~p"/dev/home")

      assert props(view, "Home") == %{
               "signedIn" => false,
               "floorsHref" => "/dev/floors",
               "ordersHref" => "/dev/orders",
               "logInHref" => "/dev/users/log-in"
             }
    end

    test "knows a signed-in user", %{conn: conn} do
      assert {:ok, view, _html} = live(log_in_user(conn, user_fixture()), ~p"/dev/home")

      assert %{"signedIn" => true} = props(view, "Home")
    end
  end

  describe "log in" do
    test "starts with an empty email", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, ~p"/dev/users/log-in")

      assert props(view, "LogIn") == %{
               "email" => "",
               "signedIn" => false,
               "logInAction" => "/users/log-in",
               "mailboxHref" => nil
             }
    end

    test "asks a signed-in user to log in again with their email", %{conn: conn} do
      user = user_fixture()

      assert {:ok, view, _html} = live(log_in_user(conn, user), ~p"/dev/users/log-in")

      assert %{"email" => email, "signedIn" => true} = props(view, "LogIn")
      assert email == user.email
    end

    test "keeps the email of a refused sign-in", %{conn: conn} do
      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"email" => "puddles@pond.example", "password" => "wrong password"}
        })

      assert {:ok, view, _html} = live(conn, ~p"/dev/users/log-in")

      assert %{"email" => "puddles@pond.example"} = props(view, "LogIn")
    end

    test "emails a link to the new confirmation page", %{conn: conn} do
      user = user_fixture()
      assert {:ok, view, _html} = live(conn, ~p"/dev/users/log-in")

      render_hook(view, "send-link", %{"email" => user.email})

      assert_email_sent(fn email ->
        assert [{_, to}] = email.to
        assert to == user.email
        assert email.text_body =~ "/dev/users/log-in/"
      end)

      flash = assert_redirect(view, ~p"/dev/users/log-in")
      assert flash["info"] =~ "If your email is in our system"
    end

    test "says the same for an unknown email and sends nothing", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, ~p"/dev/users/log-in")

      render_hook(view, "send-link", %{"email" => "nobody@pond.example"})

      assert_no_email_sent()
      flash = assert_redirect(view, ~p"/dev/users/log-in")
      assert flash["info"] =~ "If your email is in our system"
    end
  end

  describe "log in confirmation" do
    test "greets the user the link was sent to", %{conn: conn} do
      user = user_fixture()
      token = link_token(user)

      assert {:ok, view, _html} = live(conn, ~p"/dev/users/log-in/#{token}")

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

      assert {:ok, view, _html} = live(conn, ~p"/dev/users/log-in/#{link_token(user)}")

      assert %{"confirmed" => false} = props(view, "LogInConfirmation")
    end

    test "sends a bad link back to log in", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/dev/users/log-in", flash: flash}}} =
               live(conn, ~p"/dev/users/log-in/nothing")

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
