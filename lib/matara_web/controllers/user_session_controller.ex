defmodule MataraWeb.UserSessionController do
  use MataraWeb, :controller

  alias Matara.Accounts
  alias MataraWeb.UserAuth

  @sign_in_window to_timeout(minute: 15)
  @attempts_per_ip 50
  @attempts_per_email 10

  plug :limit_password_sign_in when action == :create

  def create(conn, %{"_action" => "confirmed"} = params) do
    create(conn, params, "User confirmed successfully.")
  end

  def create(conn, params) do
    create(conn, params, "Welcome back!")
  end

  # magic link login
  defp create(conn, %{"user" => %{"token" => token} = user_params}, info) do
    case Accounts.login_user_by_magic_link(token) do
      {:ok, {user, tokens_to_disconnect}} ->
        UserAuth.disconnect_sessions(tokens_to_disconnect)

        conn
        |> put_flash(:info, info)
        |> UserAuth.log_in_user(user, user_params)

      _ ->
        conn
        |> put_flash(:error, "The link is invalid or it has expired.")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  # email + password login
  defp create(conn, %{"user" => user_params}, info) do
    %{"email" => email, "password" => password} = user_params

    if user = Accounts.get_user_by_email_and_password(email, password) do
      conn
      |> put_flash(:info, info)
      |> UserAuth.log_in_user(user, user_params)
    else
      # In order to prevent user enumeration attacks, don't disclose whether the email is registered.
      conn
      |> put_flash(:error, "Invalid email or password")
      |> put_flash(:email, String.slice(email, 0, 160))
      |> redirect(to: ~p"/users/log-in")
    end
  end

  def update_password(conn, %{"user" => user_params} = params) do
    user = conn.assigns.current_scope.user
    true = Accounts.sudo_mode?(user)
    {:ok, {_user, expired_tokens}} = Accounts.update_user_password(user, user_params)

    # disconnect all existing LiveViews with old sessions
    UserAuth.disconnect_sessions(expired_tokens)

    conn
    |> put_session(:user_return_to, ~p"/users/settings")
    |> create(params, "Password updated successfully!")
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> UserAuth.log_out_user()
  end

  defp limit_password_sign_in(%{params: %{"user" => %{"token" => _}}} = conn, _opts), do: conn

  defp limit_password_sign_in(%{params: %{"user" => %{"email" => email}}} = conn, _opts) do
    email = email |> String.trim() |> String.downcase()

    with {:allow, _} <- hit({:sign_in_ip, conn.remote_ip}, @attempts_per_ip),
         {:allow, _} <- hit({:sign_in_email, email}, @attempts_per_email) do
      conn
    else
      {:deny, retry_after} ->
        minutes = ceil(retry_after / to_timeout(minute: 1))

        conn
        |> put_flash(:error, "Too many sign-in attempts. Try again in #{minutes} min.")
        |> put_flash(:email, String.slice(email, 0, 160))
        |> redirect(to: ~p"/users/log-in")
        |> halt()
    end
  end

  defp limit_password_sign_in(conn, _opts), do: conn

  defp hit(key, limit), do: Matara.RateLimit.hit(key, @sign_in_window, limit)
end
