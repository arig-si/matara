defmodule MataraWeb.Plugs.GitAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.CrossContext
  alias MataraWeb.Plugs.BearerToken
  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts), do: Keyword.fetch!(opts, :allow)

  @impl true
  def call(conn, allow) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- BearerToken.fetch(conn),
         {:ok, scope} <- CrossContext.authenticate_token(token),
         true <- scope.kind in allow do
      assign(conn, :current_scope, scope)
    else
      _ -> conn |> unauthenticated() |> halt()
    end
  end

  def unauthenticated(conn) do
    conn
    |> put_resp_header("www-authenticate", "Bearer")
    |> respond(401, Errors.message(:unauthenticated))
  end

  defp respond(conn, status, message),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(status, message)
end
