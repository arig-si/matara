defmodule MataraWeb.Plugs.BearerAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.CrossContext
  alias MataraWeb.Rest.Errors

  @runtime_refused "Only users and runners can call this route. The Runtime calls /runtime/v1."

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, format) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- bearer_token(conn),
         {:ok, scope} <- CrossContext.authenticate_token(token) do
      assign(conn, :current_scope, scope)
    else
      {:error, :forbidden} -> conn |> forbidden(format, @runtime_refused) |> halt()
      _ -> conn |> unauthenticated(format) |> halt()
    end
  end

  def bearer_token(conn) do
    with [authorization] <- get_req_header(conn, "authorization"),
         [scheme, token] <- String.split(authorization, " ", trim: true),
         "bearer" <- String.downcase(scheme, :ascii) do
      {:ok, token}
    else
      _ -> :error
    end
  end

  def unauthenticated(conn, :text) do
    conn
    |> put_resp_header("www-authenticate", "Bearer")
    |> put_resp_content_type("text/plain")
    |> send_resp(401, Errors.message(:unauthenticated))
  end

  def unauthenticated(conn, _format), do: Errors.context(conn, :unauthenticated)

  defp forbidden(conn, :text, message),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(403, message)

  defp forbidden(conn, _format, message), do: Errors.context(conn, {:forbidden, message})
end
