defmodule MataraWeb.ExtensionRequest do
  @moduledoc "One request Matara sends to an Extension for a user, or for a visitor who is not signed in."

  alias Matara.Extensions
  alias MataraWeb.HttpRelay

  @options [redirect: false, retry: false, raw: true, compressed: false]
  @timeout to_timeout(second: 30)

  @doc "Gets a small answer as a whole."
  def send(scope, identifier, path, headers \\ []) do
    with {:ok, target} <- Extensions.route_target(scope, identifier),
         {:ok, url} <- resolve(target.websocket_url, path) do
      headers = headers(headers, scope, identifier, target.key)
      request = [url: url, headers: headers, receive_timeout: @timeout, request_timeout: @timeout]

      case Req.get(@options ++ request) do
        {:ok, response} ->
          {:ok, response}

        {:error, %{reason: reason}} when reason in [:timeout, :request_timeout] ->
          {:error, :timeout}

        {:error, _error} ->
          {:error, :bad_gateway}
      end
    end
  end

  @doc """
  Streams the body of `conn` to the Extension and the answer back, both as they arrive.

  `Req` calls `read_body/1` and `write_body/2` in this process, and neither can hand the
  connection to the other, so it waits in the process dictionary.
  """
  def relay(conn, scope, identifier, path) do
    with {:ok, target} <- Extensions.route_target(scope, identifier),
         {:ok, url} <- resolve(target.websocket_url, path) do
      silence = Application.get_env(:matara, :extension_silence, to_timeout(minute: 5))
      headers = headers(conn.req_headers, scope, identifier, target.key)
      Process.put(:relayed_conn, conn)

      request =
        [url: url, into: &write_body/2, receive_timeout: silence] ++
          if conn.method == "POST" do
            [
              method: :post,
              headers: content_length(conn) ++ headers,
              body: Stream.unfold({:more, silence}, &read_body/1)
            ]
          else
            [method: :get, headers: headers]
          end

      result = Req.request(@options ++ request)
      relayed(result, Process.delete(:relayed_conn))
    else
      {:error, reason} -> {:error, reason, conn}
    end
  end

  defp read_body({:ok, _silence}), do: nil

  defp read_body({:more, silence}) do
    options = [length: 64_000, read_timeout: silence]
    {status, data, conn} = Plug.Conn.read_body(Process.get(:relayed_conn), options)
    Process.put(:relayed_conn, conn)
    {data, {status, silence}}
  end

  defp write_body({:data, data}, {request, response}) do
    case :relayed_conn |> Process.get() |> start_answer(response) |> Plug.Conn.chunk(data) do
      {:ok, conn} ->
        Process.put(:relayed_conn, conn)
        {:cont, {request, response}}

      {:error, _closed} ->
        {:halt, {request, response}}
    end
  end

  defp start_answer(%{state: :unset} = conn, response) do
    conn
    |> Plug.Conn.merge_resp_headers(answer_headers(response))
    |> Plug.Conn.send_chunked(response.status)
  end

  defp start_answer(conn, _response), do: conn

  defp relayed({:ok, response}, %{state: :unset} = conn) do
    conn = Plug.Conn.merge_resp_headers(conn, answer_headers(response))
    {:ok, Plug.Conn.send_resp(conn, response.status, "")}
  end

  defp relayed({:ok, _response}, conn), do: {:ok, conn}

  defp relayed({:error, %{reason: :timeout}}, %{state: :unset} = conn),
    do: {:error, :timeout, conn}

  defp relayed({:error, _error}, %{state: :unset} = conn), do: {:error, :bad_gateway, conn}
  defp relayed({:error, error}, _started), do: raise(error)

  defp answer_headers(response) do
    HttpRelay.end_to_end_headers(
      for {name, values} <- response.headers, name != "set-cookie" do
        {name, Enum.join(values, ", ")}
      end
    )
  end

  defp content_length(conn) do
    for value <- Plug.Conn.get_req_header(conn, "content-length"), do: {"content-length", value}
  end

  defp resolve(websocket_url, path) do
    base = URI.parse(websocket_url)
    base = %{base | scheme: String.replace_prefix(base.scheme, "ws", "http")}
    url = URI.merge(base, path)
    same? = {url.scheme, url.host, url.port} == {base.scheme, base.host, base.port}
    if same?, do: {:ok, url}, else: {:error, :bad_gateway}
  end

  defp headers(headers, scope, identifier, key) do
    kept =
      for {name, _value} = header <- HttpRelay.end_to_end_headers(headers),
          name not in ~w(authorization cookie host content-length expect),
          not String.starts_with?(name, "matara-"),
          do: header

    [
      {"authorization", "Bearer " <> key.()},
      {"matara-base-url", "#{MataraWeb.Endpoint.url()}/ext/#{identifier}/"}
    ] ++ forwarded_authorization(headers) ++ user_headers(scope) ++ kept
  end

  defp forwarded_authorization(headers) do
    for {"authorization", value} <- headers, do: {"matara-forwarded-authorization", value}
  end

  defp user_headers(nil), do: []

  defp user_headers(scope) do
    [
      {"matara-user-id", to_string(scope.user.id)},
      {"matara-user-role", to_string(scope.role)}
    ]
  end
end
