defmodule MataraWeb.Plugs.RuntimeApiAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.CrossContext
  alias MataraWeb.Plugs.BearerAuth
  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- BearerAuth.bearer_token(conn),
         {:ok, scope} <- CrossContext.authenticate_runtime_token(token) do
      assign(conn, :current_scope, scope)
    else
      {:error, :forbidden} ->
        conn
        |> Errors.context({:forbidden, "Only a Runtime Implementation can call this route."})
        |> halt()

      _ ->
        conn |> Errors.context(:unauthenticated) |> halt()
    end
  end
end
