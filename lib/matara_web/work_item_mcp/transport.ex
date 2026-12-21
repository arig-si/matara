defmodule MataraWeb.WorkItemMcp.Transport do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Anubis.Server.Transport.StreamableHTTP.Plug, as: StreamableHTTP
  alias Matara.Runtime
  alias MataraWeb.Endpoint
  alias MataraWeb.Mcp.Request

  @session_header "mcp-session-id"
  @session_salt "work item MCP session"
  @transport StreamableHTTP.init(server: MataraWeb.WorkItemMcp.Server)
  @refusals %{
    unauthenticated: {401, "Authentication required"},
    forbidden: {403, "Forbidden"},
    not_found: {404, "Not found"},
    conflict: {409, "Conflict"}
  }

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    %{subject_id: id} = scope = conn.assigns.current_scope

    with true <- get_req_header(conn, "origin") in [[], [Endpoint.url()]],
         :ok <- Request.allow_method(conn),
         {:ok, conn} <- bind_session(conn, id, get_req_header(conn, @session_header)),
         {:ok, conn} <- Request.decode_request(conn),
         {:ok, _runner} <- Runtime.clear_parked(scope, id) do
      conn
      |> register_before_send(&empty_accepted_response/1)
      |> StreamableHTTP.call(@transport)
    else
      false -> Request.refuse(conn, 403, "Origin not allowed")
      {:error, reason} -> refuse(conn, reason)
      {:response, conn} -> conn
    end
  end

  defp empty_accepted_response(%{status: 202} = conn), do: %{conn | resp_body: ""}
  defp empty_accepted_response(conn), do: conn

  # Anubis keeps a single registry. Scope the public session ID to the Work Item.
  defp bind_session(%{method: "POST"} = conn, id, []),
    do: {:ok, register_before_send(conn, &sign_session(&1, id))}

  defp bind_session(conn, id, [token]) do
    case Phoenix.Token.verify(Endpoint, @session_salt, token, max_age: :infinity) do
      {:ok, {^id, session}} -> {:ok, put_req_header(conn, @session_header, session)}
      _ -> {:error, :not_found}
    end
  end

  defp bind_session(conn, _id, _headers),
    do: {:response, Request.refuse(conn, 400, "Malformed request")}

  defp sign_session(conn, id) do
    case get_resp_header(conn, @session_header) do
      [session] ->
        put_resp_header(
          conn,
          @session_header,
          Phoenix.Token.sign(Endpoint, @session_salt, {id, session})
        )

      [] ->
        conn
    end
  end

  defp refuse(conn, reason) when is_map_key(@refusals, reason) do
    {status, message} = @refusals[reason]
    Request.refuse(conn, status, message)
  end

  defp refuse(conn, {:rule, message}) when is_binary(message),
    do: Request.refuse(conn, 409, message)

  defp refuse(conn, {:forbidden, message}) when is_binary(message),
    do: Request.refuse(conn, 403, message)

  defp refuse(conn, _reason), do: Request.refuse(conn, 500, "Internal error")
end
