defmodule MataraWeb.WorkItemMcp.Transport do
  @moduledoc false

  import Plug.Conn

  alias Anubis.MCP.Error
  alias Anubis.Server.Transport.StreamableHTTP.Plug, as: StreamableHTTP
  alias Matara.Access.Scope
  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Endpoint
  alias MataraWeb.Rest.Errors

  @session_header "mcp-session-id"
  @session_salt "work item MCP session"
  @transport StreamableHTTP.init(server: MataraWeb.WorkItemMcp.Server)

  def call(conn, _opts) do
    id = conn.path_params["id"]

    with %Scope{kind: :runner, subject_id: ^id} <- conn.assigns.current_scope,
         true <- get_req_header(conn, "origin") in [[], [Endpoint.url()]],
         :ok <- allow_method(conn),
         {:ok, conn} <- bind_session(conn, id, get_req_header(conn, @session_header)),
         {:ok, conn} <- decode_request(conn),
         {:ok, item} <- Work.find_work_item(id),
         {:ok, _runner} <- Runtime.clear_parked(item) do
      conn
      |> register_before_send(&empty_accepted_response/1)
      |> StreamableHTTP.call(@transport)
    else
      %Scope{kind: :runner} -> Errors.context(conn, :not_found)
      %Scope{} -> Errors.context(conn, :forbidden)
      false -> Errors.context(conn, :forbidden)
      {:error, reason} -> Errors.context(conn, reason)
      {:response, conn} -> conn
    end
  end

  def init(opts), do: opts

  defp empty_accepted_response(%{status: 202} = conn), do: %{conn | resp_body: ""}
  defp empty_accepted_response(conn), do: conn

  # Tool responses travel on POST. Runner wake notifications use the wake endpoint.
  defp allow_method(%{method: method}) when method in ["POST", "DELETE"], do: :ok

  defp allow_method(conn) do
    {:response, conn |> put_resp_header("allow", "POST, DELETE") |> send_resp(405, "")}
  end

  # Anubis keeps a single registry. Scope the public session ID to the Work Item.
  defp bind_session(%{method: "POST"} = conn, id, []),
    do: {:ok, register_before_send(conn, &sign_session(&1, id))}

  defp bind_session(conn, id, [token]) do
    case Phoenix.Token.verify(Endpoint, @session_salt, token, max_age: :infinity) do
      {:ok, {^id, session}} -> {:ok, put_req_header(conn, @session_header, session)}
      _ -> {:error, :not_found}
    end
  end

  defp bind_session(conn, _id, _headers), do: {:response, Errors.bad_request(conn)}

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

  defp decode_request(%{method: "POST"} = conn) do
    case read_body(conn) do
      {:ok, body, conn} -> decode_json(conn, body)
      {:more, _, conn} -> {:response, Errors.request_too_large(conn)}
      {:error, _reason} -> {:response, Errors.bad_request(conn)}
    end
  end

  defp decode_request(conn), do: {:ok, conn}

  # Keep the decimal token intact until dispatch, which forwards money as exact text.
  defp decode_json(conn, body) do
    case JSON.decode(body, nil, float: &decimal_token/1) do
      {message, nil, ""} when is_map(message) -> decode_message(conn, message)
      {_value, nil, ""} -> json_error(conn, Error.protocol(:invalid_request))
      _ -> json_error(conn, Error.protocol(:parse_error))
    end
  end

  defp decode_message(conn, %{
         "jsonrpc" => "2.0",
         "id" => id,
         "method" => "tools/call",
         "params" => %{"name" => name, "arguments" => arguments}
       })
       when (is_binary(id) or is_integer(id)) and is_binary(name) and not is_map(arguments) do
    error = Error.protocol(:invalid_params)
    json_error(conn, %{error | message: "arguments must be an object."}, id)
  end

  defp decode_message(conn, message), do: {:ok, %{conn | body_params: message}}

  defp decimal_token(token) do
    # OTP gives integer coefficients in exponent notation a synthetic ".0".
    {:json_decimal, Regex.replace(~r/^(-?\d+)\.0(e[+-]?\d+)$/i, token, "\\1\\2")}
  end

  defp json_error(conn, error, id \\ nil),
    do:
      {:response, Phoenix.Controller.json(put_status(conn, 400), Error.build_json_rpc(error, id))}
end
