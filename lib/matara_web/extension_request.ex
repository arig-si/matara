defmodule MataraWeb.ExtensionRequest do
  @moduledoc "One HTTP request Matara sends to an Extension on behalf of a user."

  alias Matara.Access.Scope
  alias Matara.Extensions
  alias MataraWeb.HttpRelay
  alias Mint.HTTP

  @timeout 30_000
  @bodiless_methods ~w(GET HEAD OPTIONS DELETE)

  def send_for_user(%Scope{} = scope, identifier, method, path, headers, body, opts \\ []) do
    with {:ok, target} <- Extensions.route_target(scope, identifier),
         {:ok, uri} <- resolve(target.websocket_url, path) do
      deadline = now() + Keyword.get(opts, :timeout, @timeout)
      headers = request_headers(headers, scope, identifier, target.key)
      body = if body == "" and method in @bodiless_methods, do: nil, else: body

      exchange(uri, method, headers, body, deadline)
    end
  end

  defp resolve(websocket_url, path) do
    base = http_uri(websocket_url)
    uri = URI.merge(base, path)

    if {uri.scheme, uri.host, uri.port} == {base.scheme, base.host, base.port},
      do: {:ok, uri},
      else: {:error, :bad_gateway}
  end

  defp http_uri(websocket_url) do
    uri = URI.parse(websocket_url)
    scheme = if uri.scheme == "wss", do: "https", else: "http"

    %{uri | scheme: scheme, port: uri.port || URI.default_port(scheme), path: uri.path || "/"}
  end

  defp request_headers(headers, scope, identifier, key) do
    kept =
      headers
      |> HttpRelay.end_to_end_headers()
      |> Enum.reject(fn {name, _value} ->
        name in ~w(authorization cookie host content-length expect) or
          String.starts_with?(name, "matara-")
      end)

    kept ++
      [
        {"authorization", "Bearer " <> key.()},
        {"matara-user-id", to_string(scope.user.id)},
        {"matara-user-role", Atom.to_string(scope.role)},
        {"matara-base-url", base_url(identifier)}
      ]
  end

  defp base_url(identifier), do: "#{MataraWeb.Endpoint.url()}/ext/#{identifier}/"

  # Errors from the client can carry the request's headers, so none leaves here.
  defp exchange(uri, method, headers, body, deadline) do
    target = if uri.query, do: "#{uri.path}?#{uri.query}", else: uri.path
    scheme = if uri.scheme == "https", do: :https, else: :http
    timeout = remaining(deadline)

    options = [
      mode: :passive,
      protocols: [:http1],
      log: false,
      skip_target_validation: true,
      transport_opts: [timeout: timeout, send_timeout: timeout, inet6: true]
    ]

    with true <- HttpRelay.valid_target?(target),
         {:ok, conn} <- HTTP.connect(scheme, uri.host, uri.port, options) do
      try do
        case HTTP.request(conn, method, target, headers, body) do
          {:ok, conn, _ref} ->
            receive_answer(conn, deadline, %{status: nil, headers: [], body: []})

          {:error, _conn, reason} ->
            failure(reason)
        end
      after
        HTTP.close(conn)
      end
    else
      false -> {:error, :bad_gateway}
      {:error, reason} -> failure(reason)
    end
  rescue
    _error -> {:error, :bad_gateway}
  catch
    :exit, _reason -> {:error, :bad_gateway}
  end

  defp receive_answer(conn, deadline, answer) do
    case HTTP.recv(conn, 0, remaining(deadline)) do
      {:ok, conn, events} ->
        case Enum.reduce(events, answer, &add_event/2) do
          {:done, answer} -> {:ok, %{answer | body: IO.iodata_to_binary(answer.body)}}
          answer -> receive_answer(conn, deadline, answer)
        end

      {:error, _conn, reason, _events} ->
        failure(reason)
    end
  end

  defp add_event({:status, _ref, status}, answer), do: %{answer | status: status, headers: []}

  defp add_event({:headers, _ref, headers}, answer),
    do: %{answer | headers: answer.headers ++ headers}

  defp add_event({:data, _ref, data}, answer), do: %{answer | body: [answer.body, data]}
  defp add_event({:done, _ref}, answer), do: {:done, answer}

  defp failure(%Mint.TransportError{reason: :timeout}), do: {:error, :timeout}
  defp failure(_reason), do: {:error, :bad_gateway}

  defp remaining(deadline), do: max(deadline - now(), 0)

  defp now, do: System.monotonic_time(:millisecond)
end
