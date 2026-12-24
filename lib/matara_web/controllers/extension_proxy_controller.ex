defmodule MataraWeb.ExtensionProxyController do
  use MataraWeb, :controller

  alias MataraWeb.ExtensionRequest
  alias MataraWeb.HttpRelay

  @body_limit 1_048_576
  @safe_methods ~w(GET HEAD OPTIONS)
  @echoing_methods ~w(TRACE TRACK CONNECT)
  @origin_wide_headers ~w(accept-ch alt-svc clear-site-data critical-ch expect-ct nel
                          origin-agent-cluster public-key-pins public-key-pins-report-only
                          report-to reporting-endpoints service-worker-allowed set-cookie
                          set-cookie2 strict-transport-security)

  def forward(conn, %{"identifier" => identifier}) do
    if String.upcase(conn.method, :ascii) in @echoing_methods do
      conn
      |> put_resp_header("allow", "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS")
      |> answer(405, "The method is not allowed.")
    else
      forward_body(conn, identifier)
    end
  end

  defp forward_body(conn, identifier) do
    case read_limited_body(conn) do
      {:ok, body, conn} -> verify_and_forward(conn, identifier, body)
      {:too_large, conn} -> answer(conn, 413, "The request body is over 1 MiB.")
      :error -> answer(conn, 400, "The request body could not be read.")
    end
  end

  defp read_limited_body(conn) do
    case read_body(conn, length: @body_limit + 1) do
      {:ok, body, conn} when byte_size(body) <= @body_limit -> {:ok, body, conn}
      {result, _body, conn} when result in [:ok, :more] -> {:too_large, conn}
      {:error, _reason} -> :error
    end
  rescue
    _error in [Bandit.HTTPError, Bandit.TransportError] -> :error
  end

  defp verify_and_forward(conn, identifier, body) do
    conn |> verify_csrf_token(body) |> send_to_extension(identifier, body)
  rescue
    _error in Plug.CSRFProtection.InvalidCSRFTokenError ->
      answer(conn, 403, "The CSRF token is missing or wrong.")
  end

  defp verify_csrf_token(%{method: method} = conn, _body) when method in @safe_methods, do: conn

  defp verify_csrf_token(conn, body),
    do: protect_from_forgery(%{conn | body_params: form_token(conn, body)})

  defp form_token(conn, body) do
    pattern =
      case get_req_header(conn, "content-type") do
        ["application/x-www-form-urlencoded" <> _] ->
          ~r/(?:\A|&)_csrf_token=([A-Za-z0-9_-]+)(?:&|\z)/

        ["multipart/form-data" <> _] ->
          ~r/; name="_csrf_token"\r\n\r\n([A-Za-z0-9_-]+)\r\n/

        _other ->
          nil
      end

    case pattern && Regex.run(pattern, body, capture: :all_but_first) do
      [token] -> %{"_csrf_token" => token}
      _none -> %{}
    end
  end

  defp send_to_extension(conn, identifier, body) do
    case rest(conn, identifier) do
      {:ok, rest} ->
        path =
          if conn.query_string == "", do: "./" <> rest, else: "./#{rest}?#{conn.query_string}"

        result =
          ExtensionRequest.send_for_user(
            conn.assigns.current_scope,
            identifier,
            conn.method,
            path,
            conn.req_headers,
            body
          )

        pass_back(conn, result)

      :error ->
        answer(conn, 404, "Not found.")
    end
  end

  defp rest(conn, identifier) do
    with ["", _ext, segment | rest] <- String.split(conn.request_path, "/", parts: 4),
         ^identifier <- URI.decode(segment),
         rest = Enum.join(rest),
         false <- HttpRelay.dot_segment?(rest) do
      {:ok, rest}
    else
      _other -> :error
    end
  end

  defp pass_back(conn, {:ok, %{status: status, headers: headers, body: body}}) do
    set = MapSet.new(conn.resp_headers, &elem(&1, 0))

    headers =
      headers
      |> HttpRelay.end_to_end_headers()
      |> Enum.reject(fn {name, _value} ->
        name in @origin_wide_headers or name in set or
          (name == "content-length" and conn.method != "HEAD")
      end)

    send_resp(%{conn | resp_headers: conn.resp_headers ++ headers}, status, body)
  end

  defp pass_back(conn, {:error, :not_found}), do: answer(conn, 404, "No such Extension.")

  defp pass_back(conn, {:error, :not_connected}),
    do: answer(conn, 502, "The Extension is not connected.")

  defp pass_back(conn, {:error, :timeout}),
    do: answer(conn, 504, "The Extension did not answer in time.")

  defp pass_back(conn, {:error, :bad_gateway}),
    do: answer(conn, 502, "The request to the Extension failed.")

  defp answer(conn, status, text) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(status, text)
  end
end
