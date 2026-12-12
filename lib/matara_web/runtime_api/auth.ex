defmodule MataraWeb.RuntimeApi.Auth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias MataraWeb.Rest.BearerAuth
  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case BearerAuth.authenticate(conn) do
      {:ok, :runtime} ->
        conn

      {:ok, _scope} ->
        conn
        |> Errors.context({:forbidden, "Only the Runtime can call /runtime/v1."})
        |> halt()

      _ ->
        conn |> Errors.context(:unauthenticated) |> halt()
    end
  end
end
