defmodule MataraWeb.Plugs.ApiAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias MataraWeb.Plugs.BearerToken
  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- BearerToken.fetch(conn),
         {:ok, %Scope{kind: :user} = scope} <- CrossContext.authenticate_token(token) do
      assign(conn, :current_scope, scope)
    else
      _ -> conn |> Errors.context(:unauthenticated) |> halt()
    end
  end
end
