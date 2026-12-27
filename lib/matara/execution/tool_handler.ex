defmodule Matara.Execution.ToolHandler do
  @moduledoc "Answers what a Harness asks of the MCP server Matara gives it."

  alias ACP2.McpRequest
  alias Matara.Access.Scope

  @server "matara"

  def handler(principal, mcp_server) do
    scope = Scope.for_principal(principal)

    fn
      %McpRequest{server_id: @server, method: "server/discover"} ->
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

      %McpRequest{server_id: @server, method: "tools/list"} = request ->
        case mcp_server.handle_request(scope, mcp(request)) do
          {:ok, result} -> reply(Map.merge(%{ttlMs: 0, cacheScope: "private"}, result))
          {:error, code, message} -> {:error, code, message}
        end

      %McpRequest{server_id: @server, method: "tools/call", params: %{"name" => name} = call} =
          request
      when is_binary(name) ->
        case Map.get(call, "arguments") do
          arguments when is_map(arguments) or is_nil(arguments) ->
            case mcp_server.handle_request(scope, mcp(request)) do
              {:ok, result} -> reply(result)
              {:error, code, message} -> {:error, code, message}
            end

          _other ->
            {:error, -32_602, "arguments must be an object"}
        end

      %McpRequest{} ->
        {:error, -32_601, "Unsupported method"}
    end
  end

  defp mcp(%McpRequest{method: method, params: params}),
    do: %{"method" => method, "params" => params}

  defp reply(result), do: {:result, Map.put(result, :resultType, "complete")}
end
