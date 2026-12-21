defmodule Matara.Execution.ToolHandler do
  @moduledoc "Answers what an agent asks of its client: the Work Item MCP, and permissions."

  alias Matara.Execution.Acp
  alias Matara.Execution.WorkerScope

  @server "matara"

  def handler(work_item_id, mcp_server) do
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

      "mcp/message", %{"serverId" => @server, "method" => "tools/list"} = params ->
        case mcp_server.handle_request(scope, request(params)) do
          {:ok, result} -> reply(Map.merge(%{ttlMs: 0, cacheScope: "private"}, result))
          {:error, code, message} -> {:error, code, message}
        end

      "mcp/message",
      %{"serverId" => @server, "method" => "tools/call", "params" => %{"name" => name} = call}
      when is_binary(name) ->
        case Map.get(call, "arguments") do
          arguments when is_map(arguments) or is_nil(arguments) ->
            case mcp_server.handle_request(
                   scope,
                   request(%{"method" => "tools/call", "params" => call})
                 ) do
              {:ok, result} -> reply(result)
              {:error, code, message} -> {:error, code, message}
            end

          _other ->
            {:error, -32_602, "arguments must be an object"}
        end

      "session/request_permission", params ->
        Acp.permission(params)

      _, _ ->
        {:error, -32_601, "Unsupported method"}
    end
  end

  defp request(params), do: Map.take(params, ["method", "params"])

  defp reply(result), do: {:mcp, Map.put(result, :resultType, "complete")}
end
