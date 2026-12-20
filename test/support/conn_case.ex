defmodule MataraWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use MataraWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      use MataraWeb, :verified_routes

      import Matara.RevisionsFixtures
      import Matara.RuntimeFixtures
      import Matara.WorkFixtures
      import MataraWeb.ConnCase
      import Phoenix.ConnTest

      # Import conveniences for testing with connections
      import Plug.Conn

      # The default endpoint for testing
      @endpoint MataraWeb.Endpoint
    end
  end

  setup tags do
    Matara.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc """
  Setup helper that registers and logs in users.

      setup :register_and_log_in_user

  It stores an updated connection and a registered user in the
  test context.
  """
  def register_and_log_in_user(%{conn: conn} = context) do
    user = Matara.AccountsFixtures.user_fixture()
    scope = Matara.Accounts.scope_for_user(user)

    opts =
      context
      |> Map.take([:token_authenticated_at])
      |> Enum.to_list()

    %{conn: log_in_user(conn, user, opts), user: user, scope: scope}
  end

  @doc """
  Logs the given `user` into the `conn`.

  It returns an updated `conn`.
  """
  def log_in_user(conn, user, opts \\ []) do
    token = Matara.Accounts.generate_user_session_token(user)

    maybe_set_token_authenticated_at(token, opts[:token_authenticated_at])

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session(:user_token, token)
  end

  @doc """
  Setup helper that registers an Owner and authorizes the REST API
  with its bearer token.

      setup :register_and_authorize_owner

  It stores an updated connection, the Owner's scope and its token in
  the test context.
  """
  def register_and_authorize_owner(%{conn: conn}) do
    {user, token} = Matara.AcceptanceFixtures.owner_fixture()
    %{conn: authorize(conn, token), scope: Matara.Accounts.scope_for_user(user), token: token}
  end

  @doc """
  Setup helper that registers an Owner and authorizes the Runtime.

      setup :register_and_authorize_runtime

  It stores an updated connection, the Owner's scope and the Runtime
  token in the test context.
  """
  def register_and_authorize_runtime(%{conn: conn}) do
    {user, _token} = Matara.AcceptanceFixtures.owner_fixture()
    runtime = Matara.AcceptanceFixtures.runtime_fixture(user)

    %{
      conn: authorize(conn, runtime),
      scope: Matara.Accounts.scope_for_user(user),
      runtime: runtime
    }
  end

  @doc """
  Setup helper that launches a Work Item and authorizes its Runner.

      setup [:register_and_authorize_runtime, :authorize_runner]

  It stores an updated connection, the Work Item's id and the runner
  token in the test context.
  """
  def authorize_runner(%{conn: conn, scope: scope, runtime: runtime}) do
    %{root_item_id: item} = Matara.WorkFixtures.work_order_fixture(scope)
    runner = Matara.AcceptanceFixtures.runner_token_fixture(runtime, item)
    %{conn: authorize(conn, runner), item: item, runner: runner}
  end

  @doc """
  Authorizes the given bearer `token` on the `conn` and sends JSON.

  It returns an updated `conn`.
  """
  def authorize(conn, token) do
    conn
    |> Plug.Conn.put_req_header("accept", "application/json")
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Plug.Conn.put_req_header("authorization", "Bearer #{token}")
  end

  def turn_email_off(_context) do
    Application.put_env(:matara, :email_enabled, false)
    on_exit(fn -> Application.put_env(:matara, :email_enabled, true) end)
  end

  defp maybe_set_token_authenticated_at(_token, nil), do: nil

  defp maybe_set_token_authenticated_at(token, authenticated_at) do
    Matara.AccountsFixtures.override_token_authenticated_at(token, authenticated_at)
  end
end
