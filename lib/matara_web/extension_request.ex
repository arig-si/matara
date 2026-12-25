defmodule MataraWeb.ExtensionRequest do
  @moduledoc "One `GET` Matara sends to an Extension for a user, or for a visitor who is not signed in."

  alias Matara.Extensions
  alias MataraWeb.HttpRelay

  @options [redirect: false, retry: false, raw: true, compressed: false]

  def send(scope, identifier, path, headers \\ []) do
    with {:ok, target} <- Extensions.route_target(scope, identifier),
         {:ok, url} <- resolve(target.websocket_url, path) do
      timeout = Application.get_env(:matara, :extension_request_timeout, 30_000)
      headers = headers(headers, scope, identifier, target.key)
      request = [url: url, headers: headers, receive_timeout: timeout, request_timeout: timeout]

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
          name not in ~w(authorization cookie host content-length),
          not String.starts_with?(name, "matara-"),
          do: header

    [
      {"authorization", "Bearer " <> key.()},
      {"matara-base-url", "#{MataraWeb.Endpoint.url()}/ext/#{identifier}/"}
    ] ++ user_headers(scope) ++ kept
  end

  defp user_headers(nil), do: []

  defp user_headers(scope) do
    [
      {"matara-user-id", to_string(scope.user.id)},
      {"matara-user-role", to_string(scope.role)}
    ]
  end
end
