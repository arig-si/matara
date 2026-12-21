defmodule Matara.Execution.ToolHandler do
  @moduledoc "Answers what an agent asks of its client: the Work Item MCP, and permissions."

  alias Matara.Execution.Tools
  alias Matara.Execution.WorkerScope

  @server "matara"

  def handler(work_item_id) do
    scope = WorkerScope.scope(work_item_id)

    fn
      "mcp/message", %{"serverId" => @server, "method" => "server/discover"} ->
        reply(%{
          ttlMs: 0,
          cacheScope: "private",
          supportedVersions: ["2026-07-28"],
          capabilities: %{tools: %{}},
          _meta: %{
            "io.modelcontextprotocol/serverInfo" => %{
              name: @server,
              version: :matara |> Application.spec(:vsn) |> to_string()
            }
          }
        })

      "mcp/message", %{"serverId" => @server, "method" => "tools/list"} ->
        reply(%{ttlMs: 0, cacheScope: "private", tools: Enum.map(Tools.list(), &describe/1)})

      "mcp/message",
      %{"serverId" => @server, "method" => "tools/call", "params" => %{"name" => name} = params}
      when is_binary(name) ->
        case Map.get(params, "arguments") do
          arguments when is_map(arguments) -> reply(call(name, scope, arguments))
          nil -> reply(call(name, scope, %{}))
          _other -> {:error, -32_602, "arguments must be an object"}
        end

      "session/request_permission", params ->
        permission(params)

      _, _ ->
        {:error, -32_601, "Unsupported method"}
    end
  end

  defp describe({name, description, schema}),
    do: %{name: name, description: description, inputSchema: schema}

  defp call(name, scope, arguments) do
    case Tools.call(name, scope, arguments) do
      {:ok, text} -> %{content: [%{type: "text", text: text}]}
      {:error, reason} -> %{isError: true, content: [%{type: "text", text: message(reason)}]}
    end
  end

  defp message(reason) when is_binary(reason), do: reason
  defp message(reason), do: "The tool failed: #{inspect(reason)}"

  defp reply(result), do: {:mcp, Map.put(result, :resultType, "complete")}

  def permission(%{"options" => options}) when is_list(options) do
    option =
      Enum.find(options, &(&1["kind"] == "allow_once")) ||
        Enum.find(options, &(&1["kind"] == "allow_always"))

    if option, do: {:selected, option["optionId"]}, else: :cancelled
  end

  def permission(_params), do: :cancelled
end
