defmodule MataraWeb.SignInRateLimitTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AccountsFixtures

  @password "correct horse battery"

  setup do
    {:ok, {user, _tokens}} =
      Matara.Accounts.update_user_password(user_fixture(), %{password: @password})

    %{user: user, ip: unique_ip()}
  end

  test "an email is limited across client addresses, in any case", %{user: user} do
    for _ <- 1..10 do
      assert error(sign_in(unique_ip(), user.email, "wrong password")) ==
               "Invalid email or password"
    end

    conn = sign_in(unique_ip(), " #{String.upcase(user.email)} ", @password)

    assert error(conn) =~ "Too many sign-in attempts"
    assert redirected_to(conn) == ~p"/users/log-in"
    refute get_session(conn, :user_token)
  end

  test "a client address is limited across emails", %{user: user, ip: ip} do
    for _ <- 1..50 do
      assert error(sign_in(ip, unique_user_email(), "wrong password")) ==
               "Invalid email or password"
    end

    conn = sign_in(ip, user.email, @password)

    assert error(conn) =~ "Too many sign-in attempts"
    refute get_session(conn, :user_token)

    assert get_session(sign_in(unique_ip(), user.email, @password), :user_token)
  end

  test "attempts from a limited address do not count against the email", %{user: user, ip: ip} do
    for _ <- 1..50, do: sign_in(ip, unique_user_email(), "wrong password")
    for _ <- 1..10, do: sign_in(ip, user.email, "wrong password")

    assert get_session(sign_in(unique_ip(), user.email, @password), :user_token)
  end

  defp sign_in(ip, email, password) do
    post(%{build_conn() | remote_ip: ip}, ~p"/users/log-in", %{
      "user" => %{"email" => email, "password" => password}
    })
  end

  defp error(conn), do: Phoenix.Flash.get(conn.assigns.flash, :error)

  defp unique_ip do
    n = System.unique_integer([:positive])
    {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}
  end
end
