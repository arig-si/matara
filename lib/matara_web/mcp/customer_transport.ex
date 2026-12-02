defmodule MataraWeb.Mcp.CustomerTransport do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Anubis.MCP.Error
  alias Anubis.Server.Registry
  alias Anubis.Server.Transport.StreamableHTTP.Plug, as: StreamableHTTP
  alias Matara.Accounts.Scope
  alias MataraWeb.{Endpoint, Rest.Errors}
  alias MataraWeb.Mcp.CustomerServer

  @session_header "mcp-session-id"
  @session_salt "customer MCP session"
  @credential_header "matara-mcp-credential"
  @registry Registry.registry_name(CustomerServer)
  @transport StreamableHTTP.init(server: CustomerServer)

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    with %Scope{kind: :person, subject_id: person_id} = scope <- conn.assigns.current_scope,
         true <- get_req_header(conn, "origin") in [[], [Endpoint.url()]],
         :ok <- allow_method(conn),
         {:ok, conn} <- bind_session(conn, person_id, get_req_header(conn, @session_header)),
         {:ok, conn} <- decode_request(conn) do
      conn
      |> attach_credential(scope)
      |> register_before_send(&prepare_response(&1, person_id))
      |> StreamableHTTP.call(@transport)
    else
      %Scope{} -> Errors.context(conn, :forbidden)
      false -> Errors.context(conn, :forbidden)
      {:error, reason} -> Errors.context(conn, reason)
      {:response, conn} -> conn
    end
  end

  defp allow_method(%{method: method}) when method in ["POST", "DELETE"], do: :ok

  defp allow_method(conn) do
    {:response, conn |> put_resp_header("allow", "POST, DELETE") |> send_resp(405, "")}
  end

  defp bind_session(%{method: "POST"} = conn, _person_id, []), do: {:ok, conn}

  defp bind_session(conn, person_id, [token]) do
    with {:ok, {^person_id, session}} when is_binary(session) <-
           Phoenix.Token.verify(Endpoint, @session_salt, token, max_age: :infinity),
         {:ok, _pid} <- Registry.Local.lookup_session(@registry, session) do
      {:ok, put_req_header(conn, @session_header, session)}
    else
      _ -> {:error, :not_found}
    end
  end

  defp bind_session(conn, _person_id, _headers), do: {:response, Errors.bad_request(conn)}

  defp attach_credential(conn, %Scope{subject_id: person_id, token_id: token_id}) do
    # Anubis retains assigns in the session. The request header travels with the queued POST.
    headers =
      Enum.reject(conn.req_headers, fn {key, _} ->
        key in ["authorization", @credential_header]
      end)

    %{conn | req_headers: headers, assigns: Map.delete(conn.assigns, :current_scope)}
    |> put_req_header(@credential_header, person_id <> ":" <> token_id)
  end

  defp prepare_response(conn, person_id) do
    # Native SSE sets its own cache header before Plug sends the response.
    conn = put_resp_header(conn, "cache-control", "no-store")
    conn = if conn.status == 202, do: %{conn | resp_body: ""}, else: conn

    case get_resp_header(conn, @session_header) do
      [session] ->
        token = Phoenix.Token.sign(Endpoint, @session_salt, {person_id, session})
        put_resp_header(conn, @session_header, token)

      [] ->
        conn
    end
  end

  defp decode_request(%{method: "POST"} = conn) do
    case read_body(conn) do
      {:ok, body, conn} -> decode_json(conn, body)
      {:more, _, conn} -> {:response, Errors.request_too_large(conn)}
      {:error, _reason} -> {:response, Errors.bad_request(conn)}
    end
  end

  defp decode_request(conn), do: {:ok, conn}

  defp decode_json(conn, body) do
    # Keep non-integer number tokens distinguishable, including exponents outside float range.
    case JSON.decode(body, nil, integer: &decode_integer/1, float: &{:json_decimal, &1}) do
      {message, nil, ""} when is_map(message) -> {:ok, %{conn | body_params: message}}
      {_value, nil, ""} -> json_error(conn, :invalid_request)
      _ -> json_error(conn, :parse_error)
    end
  end

  # Twenty bytes fit any signed 64-bit token, including its optional minus sign.
  defp decode_integer(token) when byte_size(token) <= 20, do: String.to_integer(token)
  defp decode_integer(_token), do: {:json_integer, :overflow}

  defp json_error(conn, reason) do
    payload = reason |> Error.protocol() |> Error.build_json_rpc(nil)
    {:response, Phoenix.Controller.json(put_status(conn, 400), payload)}
  end
end
