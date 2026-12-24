defmodule MataraWeb.HttpRelay do
  @moduledoc false

  @hop_headers ~w(connection keep-alive proxy-authenticate proxy-authorization proxy-connection
                  te trailer transfer-encoding upgrade)

  def dot_segment?(target) do
    [path | _query] = :binary.split(target, "?")

    # Inspect the path without rewriting it. Decode dots and separators even
    # when unrelated percent escapes elsewhere in the path are malformed.
    path = Regex.replace(~r/%2e/i, path, ".")
    path = Regex.replace(~r/%2f|%5c|\\/i, path, "/")
    Enum.any?(:binary.split(path, "/", [:global]), &(&1 in [".", ".."]))
  end

  def end_to_end_headers(headers) do
    headers = Enum.map(headers, fn {name, value} -> {String.downcase(name, :ascii), value} end)

    nominated = connection_options(headers)
    Enum.reject(headers, fn {name, _value} -> name in @hop_headers or name in nominated end)
  end

  defp connection_options(headers) do
    for {"connection", value} <- headers,
        name <- :binary.split(value, ",", [:global]) do
      name |> String.trim() |> String.downcase(:ascii)
    end
  end
end
