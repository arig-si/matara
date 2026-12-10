defmodule MataraWeb.Rest.BearerAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.CrossContext
  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, format) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with [authorization] <- get_req_header(conn, "authorization"),
         [scheme, token] <- String.split(authorization, " ", trim: true),
         "bearer" <- String.downcase(scheme, :ascii),
         {:ok, scope} <- CrossContext.authenticate_token(token) do
      assign(conn, :current_scope, scope)
    else
      _ -> conn |> unauthenticated(format) |> halt()
    end
  end

  def unauthenticated(conn, :text) do
    conn
    |> put_resp_header("www-authenticate", "Bearer")
    |> put_resp_content_type("text/plain")
    |> send_resp(401, Errors.message(:unauthenticated))
  end

  def unauthenticated(conn, _format), do: Errors.context(conn, :unauthenticated)
end
