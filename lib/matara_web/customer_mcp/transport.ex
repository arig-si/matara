defmodule MataraWeb.CustomerMcp.Transport do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Anubis.MCP.Error
  alias Anubis.Server.Registry
  alias Anubis.Server.Transport.StreamableHTTP.Plug, as: StreamableHTTP
  alias Matara.Access.Scope
  alias MataraWeb.CustomerMcp.Server
  alias MataraWeb.Endpoint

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
         :ok <- allow_method(conn),
         {:ok, conn} <- bind_session(conn, user_id, get_req_header(conn, @session_header)),
         {:ok, conn} <- decode_request(conn) do
      conn
      |> delete_req_header("authorization")
      |> register_before_send(&prepare_response(&1, user_id))
      |> StreamableHTTP.call(@transport)
    else
      false -> refuse(conn, 403, "Origin not allowed")
      {:response, conn} -> conn
    end
  end

  defp allow_method(%{method: method}) when method in ["POST", "DELETE"], do: :ok

  defp allow_method(conn) do
    {:response, conn |> put_resp_header("allow", "POST, DELETE") |> send_resp(405, "")}
  end

  defp bind_session(%{method: "POST"} = conn, _user_id, []), do: {:ok, conn}

  defp bind_session(conn, user_id, [token]) do
    with {:ok, {^user_id, session}} when is_binary(session) <-
           Phoenix.Token.verify(Endpoint, @session_salt, token, max_age: :infinity),
         {:ok, _pid} <- Registry.Local.lookup_session(@registry, session) do
      {:ok, put_req_header(conn, @session_header, session)}
    else
      _ -> {:response, refuse(conn, 404, "Session not found")}
    end
  end

  defp bind_session(conn, _user_id, _headers),
    do: {:response, refuse(conn, 400, "Malformed request")}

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

  defp decode_request(%{method: "POST"} = conn) do
    case read_body(conn) do
      {:ok, body, conn} -> decode_json(conn, body)
      {:more, _, conn} -> {:response, refuse(conn, 413, "Request body too large")}
      {:error, _reason} -> {:response, refuse(conn, 400, "Malformed request")}
    end
  end

  defp decode_request(conn), do: {:ok, conn}

  defp decode_json(conn, body) do
    # Keep non-integer number tokens distinguishable, including exponents outside float range.
    case JSON.decode(body, nil, integer: &decode_integer/1, float: &{:json_decimal, &1}) do
      {message, nil, ""} when is_map(message) -> {:ok, %{conn | body_params: message}}
      {_value, nil, ""} -> {:response, json_error(conn, 400, Error.protocol(:invalid_request))}
      _ -> {:response, json_error(conn, 400, Error.protocol(:parse_error))}
    end
  end

  # Twenty bytes fit any signed 64-bit token, including its optional minus sign.
  defp decode_integer(token) when byte_size(token) <= 20, do: String.to_integer(token)
  defp decode_integer(_token), do: {:json_integer, :overflow}

  defp refuse(conn, status, message),
    do: json_error(conn, status, Error.protocol(:invalid_request, %{message: message}))

  defp json_error(conn, status, error),
    do: Phoenix.Controller.json(put_status(conn, status), Error.build_json_rpc(error, nil))
end
