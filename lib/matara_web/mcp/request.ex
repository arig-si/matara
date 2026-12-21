defmodule MataraWeb.Mcp.Request do
  @moduledoc false

  import Plug.Conn

  alias Anubis.MCP.Error

  def allow_method(%{method: method}) when method in ["POST", "DELETE"], do: :ok

  def allow_method(conn) do
    {:response, conn |> put_resp_header("allow", "POST, DELETE") |> send_resp(405, "")}
  end

  def decode_request(%{method: "POST"} = conn) do
    case read_body(conn) do
      {:ok, body, conn} -> decode_json(conn, body)
      {:more, _, conn} -> {:response, refuse(conn, 413, "Request body too large")}
      {:error, _reason} -> {:response, refuse(conn, 400, "Malformed request")}
    end
  end

  def decode_request(conn), do: {:ok, conn}

  def refuse(conn, status, message),
    do: json_error(conn, status, Error.protocol(:invalid_request, %{message: message}))

  def json_error(conn, status, error),
    do: Phoenix.Controller.json(put_status(conn, status), Error.build_json_rpc(error, nil))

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
end
