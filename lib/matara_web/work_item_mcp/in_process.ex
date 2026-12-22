defmodule MataraWeb.WorkItemMcp.InProcess do
  @moduledoc false
  @behaviour Matara.Execution.McpServer

  alias Anubis.MCP.Error
  alias Anubis.Protocol.Registry
  alias Anubis.Server.Context
  alias Anubis.Server.Frame
  alias MataraWeb.WorkItemMcp.Server

  @protocol "2025-11-25"
  @methods ~w(tools/list tools/call)

  @impl true
  def handle_request(scope, %{"method" => method} = request) when method in @methods do
    case Server.handle_request(request, frame(scope)) do
      {:reply, result, _frame} -> {:ok, plain(result)}
      {:error, %Error{} = error, _frame} -> {:error, error.code, message(error)}
    end
  end

  def handle_request(_scope, _request), do: {:error, -32_601, "Unsupported method"}

  defp frame(scope) do
    {:ok, protocol_module} = Registry.get(@protocol)

    %Frame{
      assigns: %{current_scope: scope},
      context: %Context{protocol_version: @protocol, protocol_module: protocol_module}
    }
  end

  defp plain(result), do: result |> JSON.encode!() |> JSON.decode!()

  defp message(%Error{data: %{message: detail}}) when is_binary(detail), do: detail
  defp message(%Error{message: message}) when is_binary(message), do: message
  defp message(%Error{reason: reason}), do: to_string(reason)
end
