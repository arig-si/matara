defmodule MataraWeb.Plugs.ApiAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias MataraWeb.Plugs.BearerToken
  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts),
    do: %{kind: Keyword.fetch!(opts, :kind), refused: Keyword.fetch!(opts, :refused)}

  @impl true
  def call(conn, %{kind: kind, refused: refused}) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- BearerToken.fetch(conn),
         {:ok, %Scope{kind: ^kind} = scope} <- CrossContext.authenticate_token(token) do
      assign(conn, :current_scope, scope)
    else
      {:ok, %Scope{}} -> refuse(conn, refused)
      {:error, :forbidden} -> refuse(conn, refused)
      _ -> conn |> Errors.context(:unauthenticated) |> halt()
    end
  end

  defp refuse(conn, refused), do: conn |> Errors.context({:forbidden, refused}) |> halt()
end
