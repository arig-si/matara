defmodule MataraWeb.UserLive.LoginTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias Matara.Accounts.UserToken
  alias Matara.Repo

  describe "log in" do
    test "starts with an empty email", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, ~p"/users/log-in")

      assert props(view, "LogIn") == %{
               "email" => "",
               "signedIn" => false,
               "logInAction" => "/users/log-in",
               "emailLogIn" => true,
               "mailboxHref" => nil
             }
    end

    test "asks a signed-in user to log in again with their email", %{conn: conn} do
      user = user_fixture()

      assert {:ok, view, _html} = live(log_in_user(conn, user), ~p"/users/log-in")

      assert %{"email" => email, "signedIn" => true} = props(view, "LogIn")
      assert email == user.email
    end

    test "keeps the email of a refused sign-in", %{conn: conn} do
      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"email" => "puddles@pond.example", "password" => "wrong password"}
        })

      assert {:ok, view, _html} = live(conn, ~p"/users/log-in")

      assert %{"email" => "puddles@pond.example"} = props(view, "LogIn")
    end

    test "emails a link to the new confirmation page", %{conn: conn} do
      user = user_fixture()
      assert {:ok, view, _html} = live(conn, ~p"/users/log-in")

      render_hook(view, "send-link", %{"email" => user.email})

      assert_email_sent(fn email ->
        assert [{_, to}] = email.to
        assert to == user.email
        assert email.text_body =~ "/users/log-in/"
      end)

      flash = assert_redirect(view, ~p"/users/log-in")
      assert flash["info"] =~ "If your email is in our system"
    end

    test "says the same for an unknown email and sends nothing", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, ~p"/users/log-in")

      render_hook(view, "send-link", %{"email" => "nobody@pond.example"})

      assert_no_email_sent()
      flash = assert_redirect(view, ~p"/users/log-in")
      assert flash["info"] =~ "If your email is in our system"
    end
  end

  describe "log in with email off" do
    setup :turn_email_off

    test "does not offer a link by email", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, ~p"/users/log-in")

      assert %{"emailLogIn" => false, "logInAction" => "/users/log-in"} = props(view, "LogIn")
    end

    test "answers as usual and makes no link", %{conn: conn} do
      user = user_fixture()
      assert {:ok, view, _html} = live(conn, ~p"/users/log-in")

      render_hook(view, "send-link", %{"email" => user.email})

      assert_no_email_sent()
      refute Repo.get_by(UserToken, user_id: user.id, context: "login")
      flash = assert_redirect(view, ~p"/users/log-in")
      assert flash["info"] =~ "If your email is in our system"
    end
  end

  defp props(view, name), do: LiveSvelte.Test.get_svelte(view, name: name).props
end
