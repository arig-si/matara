defmodule MataraWeb.Plugs.UserApiAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias MataraWeb.Plugs.BearerToken
  alias MataraWeb.Rest.Errors

  @refused "Only a user can call this route. A Runner calls /runtime/v1/runner and /worker/v1, " <>
             "and the Runtime calls /runtime/v1."

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- BearerToken.fetch(conn),
         {:ok, %Scope{kind: :user} = scope} <- CrossContext.authenticate_token(token) do
      assign(conn, :current_scope, scope)
    else
      {:ok, %Scope{}} -> refuse(conn)
      {:error, :forbidden} -> refuse(conn)
      _ -> conn |> Errors.context(:unauthenticated) |> halt()
    end
  end

  defp refuse(conn), do: conn |> Errors.context({:forbidden, @refused}) |> halt()
end
