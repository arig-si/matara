defmodule MataraWeb.CustomerMcp.Transport do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Anubis.Server.Registry
  alias Anubis.Server.Transport.StreamableHTTP.Plug, as: StreamableHTTP
  alias Matara.Access.Scope
  alias MataraWeb.CustomerMcp.Server
  alias MataraWeb.Endpoint
  alias MataraWeb.Mcp.Request

  @session_header "mcp-session-id"
  @session_salt "customer MCP session"
  @registry Registry.registry_name(Server)
  @transport StreamableHTTP.init(server: Server)

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    %Scope{subject_id: user_id} = conn.assigns.current_scope

    with true <- get_req_header(conn, "origin") in [[], [Endpoint.url()]],
         :ok <- Request.allow_method(conn),
         {:ok, conn} <- bind_session(conn, user_id, get_req_header(conn, @session_header)),
         {:ok, conn} <- Request.decode_request(conn) do
      conn
      |> delete_req_header("authorization")
      |> register_before_send(&prepare_response(&1, user_id))
      |> StreamableHTTP.call(@transport)
    else
      false -> Request.refuse(conn, 403, "Origin not allowed")
      {:response, conn} -> conn
    end
  end

  defp bind_session(%{method: "POST"} = conn, _user_id, []), do: {:ok, conn}

  defp bind_session(conn, user_id, [token]) do
    with {:ok, {^user_id, session}} when is_binary(session) <-
           Phoenix.Token.verify(Endpoint, @session_salt, token, max_age: :infinity),
         {:ok, _pid} <- Registry.Local.lookup_session(@registry, session) do
      {:ok, put_req_header(conn, @session_header, session)}
    else
      _ -> {:response, Request.refuse(conn, 404, "Session not found")}
    end
  end

  defp bind_session(conn, _user_id, _headers),
    do: {:response, Request.refuse(conn, 400, "Malformed request")}

  defp prepare_response(conn, user_id) do
    # Native SSE sets its own cache header before Plug sends the response.
    conn = put_resp_header(conn, "cache-control", "no-store")
    conn = if conn.status == 202, do: %{conn | resp_body: ""}, else: conn

    case get_resp_header(conn, @session_header) do
      [session] ->
        token = Phoenix.Token.sign(Endpoint, @session_salt, {user_id, session})
        put_resp_header(conn, @session_header, token)

      [] ->
        conn
    end
  end
end
