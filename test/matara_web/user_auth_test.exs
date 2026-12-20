defmodule MataraWeb.UserAuthTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AccountsFixtures

  alias Matara.Accounts
  alias MataraWeb.UserAuth
  alias Phoenix.LiveView.Socket
  alias Phoenix.Socket.Broadcast

  @remember_me_cookie "_matara_web_user_remember_me"

  setup %{conn: conn} do
    conn =
      conn
      |> Map.replace!(:secret_key_base, MataraWeb.Endpoint.config(:secret_key_base))
      |> init_test_session(%{})

    %{user: %{user_fixture() | authenticated_at: DateTime.utc_now(:second)}, conn: conn}
  end

  defp socket do
    %Socket{
      endpoint: MataraWeb.Endpoint,
      assigns: %{__changed__: %{}, flash: %{}},
      private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}, live_temp: %{}}
    }
  end

  describe "log_in_user/3" do
    test "stores the user token in the session", %{conn: conn, user: user} do
      conn = UserAuth.log_in_user(conn, user)

      assert token = get_session(conn, :user_token)
      assert get_session(conn, :live_socket_id) == "users_sessions:#{Base.url_encode64(token)}"
      assert redirected_to(conn) == ~p"/"
      assert Accounts.get_user_by_session_token(token)
    end

    test "clears everything previously stored in the session", %{conn: conn, user: user} do
      conn = conn |> put_session(:to_be_removed, "value") |> UserAuth.log_in_user(user)

      refute get_session(conn, :to_be_removed)
    end

    test "keeps the session when re-authenticating", %{conn: conn, user: user} do
      conn =
        conn
        |> assign(:current_scope, Accounts.scope_for_user(user))
        |> put_session(:to_be_removed, "value")
        |> UserAuth.log_in_user(user)

      assert get_session(conn, :to_be_removed)
    end

    test "clears the session when another user logs in", %{conn: conn, user: user} do
      conn =
        conn
        |> assign(:current_scope, Accounts.scope_for_user(user_fixture()))
        |> put_session(:to_be_removed, "value")
        |> UserAuth.log_in_user(user)

      refute get_session(conn, :to_be_removed)
    end

    test "redirects to the path stored as user_return_to", %{conn: conn, user: user} do
      conn = conn |> put_session(:user_return_to, "/hello") |> UserAuth.log_in_user(user)

      assert redirected_to(conn) == "/hello"
      refute get_session(conn, :user_return_to)
    end

    test "redirects to settings when the user is already logged in", %{conn: conn, user: user} do
      conn =
        conn
        |> assign(:current_scope, Accounts.scope_for_user(user))
        |> UserAuth.log_in_user(user)

      assert redirected_to(conn) == ~p"/users/settings"
    end

    test "writes a cookie if remember_me is configured", %{conn: conn, user: user} do
      conn =
        conn
        |> fetch_cookies()
        |> UserAuth.log_in_user(user, %{"remember_me" => "true"})

      assert get_session(conn, :user_token) == conn.cookies[@remember_me_cookie]
      assert get_session(conn, :user_remember_me)

      assert %{value: signed_token, max_age: max_age} = conn.resp_cookies[@remember_me_cookie]
      assert signed_token != get_session(conn, :user_token)
      assert max_age == 14 * 24 * 60 * 60
    end

    test "writes no cookie without remember_me", %{conn: conn, user: user} do
      conn = UserAuth.log_in_user(conn, user)

      refute conn.resp_cookies[@remember_me_cookie]
    end

    test "writes a cookie if remember_me was set in the previous session", %{
      conn: conn,
      user: user
    } do
      conn =
        conn
        |> fetch_cookies()
        |> put_session(:user_remember_me, true)
        |> UserAuth.log_in_user(user)

      assert get_session(conn, :user_remember_me)
      assert conn.resp_cookies[@remember_me_cookie]
    end
  end

  describe "log_out_user/1" do
    test "erases the session and the cookie", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)

      conn =
        conn
        |> put_session(:user_token, user_token)
        |> put_req_cookie(@remember_me_cookie, user_token)
        |> fetch_cookies()
        |> UserAuth.log_out_user()

      refute get_session(conn, :user_token)
      assert %{max_age: 0} = conn.resp_cookies[@remember_me_cookie]
      assert redirected_to(conn) == ~p"/"
      refute Accounts.get_user_by_session_token(user_token)
    end

    test "disconnects the user's live sessions", %{conn: conn} do
      live_socket_id = "users_sessions:abcdef-token"
      MataraWeb.Endpoint.subscribe(live_socket_id)

      conn |> put_session(:live_socket_id, live_socket_id) |> UserAuth.log_out_user()

      assert_receive %Broadcast{event: "disconnect", topic: ^live_socket_id}
    end

    test "works when the user is already logged out", %{conn: conn} do
      conn = conn |> fetch_cookies() |> UserAuth.log_out_user()

      refute get_session(conn, :user_token)
      assert redirected_to(conn) == ~p"/"
    end
  end

  describe "fetch_current_scope_for_user/2" do
    test "authenticates the user from the session", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)

      conn =
        conn |> put_session(:user_token, user_token) |> UserAuth.fetch_current_scope_for_user([])

      assert conn.assigns.current_scope.user.id == user.id
      assert get_session(conn, :user_token) == user_token
    end

    test "authenticates the user from the remember me cookie", %{conn: conn, user: user} do
      logged_in_conn =
        conn |> fetch_cookies() |> UserAuth.log_in_user(user, %{"remember_me" => "true"})

      user_token = logged_in_conn.cookies[@remember_me_cookie]
      %{value: signed_token} = logged_in_conn.resp_cookies[@remember_me_cookie]

      conn =
        conn
        |> put_req_cookie(@remember_me_cookie, signed_token)
        |> UserAuth.fetch_current_scope_for_user([])

      assert conn.assigns.current_scope.user.id == user.id
      assert get_session(conn, :user_token) == user_token
      assert get_session(conn, :user_remember_me)

      assert get_session(conn, :live_socket_id) ==
               "users_sessions:#{Base.url_encode64(user_token)}"
    end

    test "reissues a session token older than seven days", %{conn: conn, user: user} do
      eight_days_ago = DateTime.shift(DateTime.utc_now(:second), day: -8)
      user_token = Accounts.generate_user_session_token(user)
      override_token_inserted_at(user_token, eight_days_ago)

      conn =
        conn
        |> assign(:current_scope, Accounts.scope_for_user(user))
        |> put_session(:user_token, user_token)
        |> UserAuth.fetch_current_scope_for_user([])

      assert conn.assigns.current_scope.user.id == user.id
      assert new_token = get_session(conn, :user_token)
      assert new_token != user_token
      assert Accounts.get_user_by_session_token(new_token)
    end

    test "extends the remember me cookie when it reissues the token", %{conn: conn, user: user} do
      eight_days_ago = DateTime.shift(DateTime.utc_now(:second), day: -8)
      user_token = Accounts.generate_user_session_token(user)
      override_token_inserted_at(user_token, eight_days_ago)

      conn =
        conn
        |> assign(:current_scope, Accounts.scope_for_user(user))
        |> put_session(:user_token, user_token)
        |> put_session(:user_remember_me, true)
        |> fetch_cookies()
        |> UserAuth.fetch_current_scope_for_user([])

      assert new_token = get_session(conn, :user_token)
      assert new_token != user_token
      assert conn.resp_cookies[@remember_me_cookie]
    end

    test "keeps a session token younger than seven days", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)

      conn =
        conn |> put_session(:user_token, user_token) |> UserAuth.fetch_current_scope_for_user([])

      assert get_session(conn, :user_token) == user_token
    end

    test "assigns no user without a session or cookie", %{conn: conn} do
      conn = UserAuth.fetch_current_scope_for_user(conn, [])

      assert conn.assigns.current_scope == nil
    end

    test "assigns no user for an unknown token", %{conn: conn} do
      conn =
        conn |> put_session(:user_token, "unknown") |> UserAuth.fetch_current_scope_for_user([])

      assert conn.assigns.current_scope == nil
    end
  end

  describe "on_mount :mount_current_scope" do
    setup %{conn: conn} do
      %{conn: UserAuth.fetch_current_scope_for_user(conn, [])}
    end

    test "assigns current_scope based on a valid user_token", %{user: user} do
      user_token = Accounts.generate_user_session_token(user)
      session = %{"user_token" => user_token}

      {:cont, updated_socket} =
        UserAuth.on_mount(:mount_current_scope, %{}, session, socket())

      assert updated_socket.assigns.current_scope.user.id == user.id
    end

    test "assigns nil to current_scope with an invalid user_token" do
      session = %{"user_token" => "invalid_token"}

      {:cont, updated_socket} =
        UserAuth.on_mount(:mount_current_scope, %{}, session, socket())

      assert updated_socket.assigns.current_scope == nil
    end

    test "assigns nil to current_scope without a session" do
      {:cont, updated_socket} =
        UserAuth.on_mount(:mount_current_scope, %{}, %{}, socket())

      assert updated_socket.assigns.current_scope == nil
    end
  end

  describe "on_mount :require_authenticated" do
    test "authenticates current_scope based on a valid user_token", %{user: user} do
      user_token = Accounts.generate_user_session_token(user)
      session = %{"user_token" => user_token}

      {:cont, updated_socket} =
        UserAuth.on_mount(:require_authenticated, %{}, session, socket())

      assert updated_socket.assigns.current_scope.user.id == user.id
    end

    test "redirects to the login page with an invalid user_token" do
      session = %{"user_token" => "invalid_token"}
      socket = socket()

      {:halt, updated_socket} = UserAuth.on_mount(:require_authenticated, %{}, session, socket)

      assert updated_socket.assigns.current_scope == nil
      assert {:redirect, %{to: "/users/log-in"}} = updated_socket.redirected
    end

    test "redirects to the login page without a session" do
      socket = socket()

      {:halt, updated_socket} = UserAuth.on_mount(:require_authenticated, %{}, %{}, socket)

      assert {:redirect, %{to: "/users/log-in"}} = updated_socket.redirected
    end
  end

  describe "on_mount :require_sudo_mode" do
    test "allows a user who authenticated in the last ten minutes", %{user: user} do
      user_token = Accounts.generate_user_session_token(user)
      session = %{"user_token" => user_token}

      assert {:cont, _socket} =
               UserAuth.on_mount(:require_sudo_mode, %{}, session, socket())
    end

    test "redirects to the login page when the authentication is older", %{user: user} do
      user_token = Accounts.generate_user_session_token(user)

      override_token_authenticated_at(
        user_token,
        DateTime.shift(DateTime.utc_now(:second), minute: -11)
      )

      session = %{"user_token" => user_token}
      socket = socket()

      {:halt, updated_socket} = UserAuth.on_mount(:require_sudo_mode, %{}, session, socket)

      assert {:redirect, %{to: "/users/log-in"}} = updated_socket.redirected
    end
  end

  describe "require_authenticated_user/2" do
    test "redirects when the user is not authenticated", %{conn: conn} do
      conn =
        conn
        |> fetch_flash()
        |> assign(:current_scope, nil)
        |> UserAuth.require_authenticated_user([])

      assert conn.halted
      assert redirected_to(conn) == ~p"/users/log-in"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "You must log in to access this page."
    end

    test "stores the path to redirect to on GET", %{conn: conn} do
      halted_conn =
        %{conn | path_info: ["foo"], query_string: ""}
        |> fetch_flash()
        |> assign(:current_scope, nil)
        |> UserAuth.require_authenticated_user([])

      assert get_session(halted_conn, :user_return_to) == "/foo"

      halted_conn =
        %{conn | path_info: ["foo"], query_string: "bar=baz"}
        |> fetch_flash()
        |> assign(:current_scope, nil)
        |> UserAuth.require_authenticated_user([])

      assert get_session(halted_conn, :user_return_to) == "/foo?bar=baz"

      halted_conn =
        %{conn | path_info: ["foo"], query_string: "bar", method: "POST"}
        |> fetch_flash()
        |> assign(:current_scope, nil)
        |> UserAuth.require_authenticated_user([])

      refute get_session(halted_conn, :user_return_to)
    end

    test "does nothing when the user is authenticated", %{conn: conn, user: user} do
      conn =
        conn
        |> fetch_flash()
        |> assign(:current_scope, Accounts.scope_for_user(user))
        |> UserAuth.require_authenticated_user([])

      refute conn.halted
      refute conn.status
    end
  end

  describe "disconnect_sessions/1" do
    test "broadcasts disconnect to the live socket of each token" do
      token = "token-to-disconnect"
      topic = "users_sessions:#{Base.url_encode64(token)}"
      MataraWeb.Endpoint.subscribe(topic)

      UserAuth.disconnect_sessions([%{token: token}])

      assert_receive %Broadcast{event: "disconnect", topic: ^topic}
    end
  end

  describe "signed_in_path/1" do
    test "is the root for a visitor", %{conn: conn} do
      assert UserAuth.signed_in_path(conn) == ~p"/"
    end
  end
end
