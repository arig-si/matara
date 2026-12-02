defmodule MataraWeb.CustomerMcp.Result do
  @moduledoc false

  alias MataraWeb.Rest.Errors

  @server_key "io.modelcontextprotocol/serverInfo"

  def tool(payload) do
    complete(%{
      "structuredContent" => payload,
      "content" => text_content(JSON.encode!(payload))
    })
  end

  def tool_error(reason) do
    complete(%{"isError" => true, "content" => text_content(Errors.message(reason))})
  end

  def complete(fields), do: fields |> Map.put("resultType", "complete") |> with_server_info()

  def with_server_info(result) do
    info = %{"name" => "matara", "version" => to_string(Application.spec(:matara, :vsn))}
    Map.update(result, "_meta", %{@server_key => info}, &Map.put(&1, @server_key, info))
  end

  def internal_error, do: %{"code" => -32603, "message" => "Internal error"}

  defp text_content(text), do: [%{"type" => "text", "text" => text}]
end
