defmodule Matara.Revisions.MCPServers do
  @moduledoc false

  alias Matara.Revisions.Configuration

  @harnesses ~w(codex claude_code claude-code)
  @field_token ~r/\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/
  @controlled_headers ~w(host content-length connection keep-alive proxy-connection
                         proxy-authenticate proxy-authorization te trailer transfer-encoding
                         upgrade mcp-session-id mcp-protocol-version)

  def supported_harness?(harness), do: harness in @harnesses

  def normalize(servers) when is_list(servers) do
    servers
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {server, index},
                                                     {:ok, declarations, names} ->
      path = "[#{index}]"

      with {:ok, name, url, headers} <- declaration(server, path, names),
           :ok <- validate_headers(headers, path <> ".headers") do
        entry = %{"name" => name, "url" => url, "headers" => headers}
        {:cont, {:ok, [entry | declarations], MapSet.put(names, name)}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, declarations, _names} -> {:ok, Enum.reverse(declarations)}
      {:error, _} = error -> error
    end
  end

  def normalize(_servers), do: {:error, "must be an array"}

  defp declaration(server, path, names) when is_map(server) and not is_struct(server) do
    name = Map.get(server, "name")
    url = Map.get(server, "url")

    cond do
      not Configuration.key?(name) ->
        {:error, "#{path}.name must be a Key"}

      name == "matara" ->
        {:error, "#{path}.name is reserved"}

      MapSet.member?(names, name) ->
        {:error, "#{path}.name must be unique within the Station"}

      not http_url?(url) ->
        {:error, "#{path}.url must be an absolute HTTP(S) URL without userinfo or a fragment"}

      Map.keys(server) -- ~w(name url headers) != [] ->
        {:error, "#{path} has an unsupported field"}

      true ->
        {:ok, name, url, Map.get(server, "headers", %{})}
    end
  end

  defp declaration(_server, path, _names), do: {:error, "#{path} must be an object"}

  defp http_url?(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil, fragment: nil, port: port}} ->
        scheme in ["http", "https"] and host not in [nil, ""] and port in 1..65_535 and
          not Regex.match?(~r/%(?![a-fA-F0-9]{2})/, url)

      _ ->
        false
    end
  end

  defp http_url?(_url), do: false

  defp validate_headers(headers, path) when is_map(headers) and not is_struct(headers) do
    headers
    |> Enum.sort()
    |> Enum.reduce_while(MapSet.new(), fn {name, value}, seen ->
      with :ok <- validate_header_name(name, path),
           lowercase = String.downcase(name),
           false <- MapSet.member?(seen, lowercase),
           :ok <- validate_header_value(value, "#{path}.#{name}") do
        {:cont, MapSet.put(seen, lowercase)}
      else
        true -> {:halt, {:error, "#{path}.#{name} duplicates a header name"}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      %MapSet{} -> :ok
      {:error, _} = error -> error
    end
  end

  defp validate_headers(_headers, path), do: {:error, "#{path} must be an object"}

  defp validate_header_name(name, path) do
    cond do
      not is_binary(name) or not Regex.match?(@field_token, name) ->
        {:error, "#{path} contains an invalid HTTP field name"}

      String.downcase(name) in @controlled_headers ->
        {:error, "#{path}.#{name} is controlled by the MCP proxy"}

      true ->
        :ok
    end
  end

  defp validate_header_value(%{"secret" => name} = reference, path)
       when map_size(reference) == 1 do
    if Configuration.key?(name), do: :ok, else: {:error, "#{path}.secret must be a Key"}
  end

  defp validate_header_value(value, path) do
    if Configuration.http_field_value?(value),
      do: :ok,
      else: {:error, "#{path} must be a single-line ASCII HTTP field value or a secret reference"}
  end
end
