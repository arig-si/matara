defmodule MataraWeb.Plugs.RuntimeApiRunnerAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias MataraWeb.Plugs.BearerAuth
  alias MataraWeb.Rest.Errors

  @refused "Only the Runner of a Work Item can call /runtime/v1/runner."

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- BearerAuth.bearer_token(conn),
         {:ok, %Scope{kind: :runner} = scope} <- CrossContext.authenticate_token(token) do
      assign(conn, :current_scope, scope)
    else
      {:ok, %Scope{}} -> refuse(conn)
      {:error, :forbidden} -> refuse(conn)
      _ -> conn |> Errors.context(:unauthenticated) |> halt()
    end
  end

  defp refuse(conn), do: conn |> Errors.context({:forbidden, @refused}) |> halt()
end
