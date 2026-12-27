defmodule MataraWeb.WorkItemMcp.InProcess do
  @moduledoc false
  @behaviour Matara.Execution.McpServer

  alias Anubis.MCP.Error
  alias Anubis.Protocol.Registry
  alias Anubis.Server.Context
  alias Anubis.Server.Frame
  alias Matara.Execution
  alias MataraWeb.WorkItemMcp.Server

  @protocol "2025-11-25"
  @methods ~w(tools/list tools/call)

  @impl true
  def handle_request(scope, %{"method" => method} = request) when method in @methods do
    frame = scope |> frame() |> assign_providers(method) |> assign_extension_tools(request)

    case Server.handle_request(request, frame) do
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

  defp assign_providers(frame, "tools/list") do
    {:ok, names} = Execution.web_provider_names(frame.assigns.current_scope)
    {:ok, providers} = Execution.decision_providers(frame.assigns.current_scope)

    frame
    |> Frame.assign(:web_provider_names, names)
    |> Frame.assign(:decision_providers, providers)
  end

  defp assign_providers(frame, "tools/call"), do: frame

  defp assign_extension_tools(frame, %{"method" => "tools/call", "params" => %{"name" => name}}) do
    if Enum.any?(Server.__components__(:tool), &(&1.name == name)),
      do: frame,
      else: assign_extension_tools(frame)
  end

  defp assign_extension_tools(frame, _request), do: assign_extension_tools(frame)

  defp assign_extension_tools(frame) do
    {:ok, tools} = Execution.extension_tools(frame.assigns.current_scope)
    Frame.assign(frame, :extension_tools, tools)
  end

  defp plain(result), do: result |> JSON.encode!() |> JSON.decode!()

  defp message(%Error{data: %{message: detail}}) when is_binary(detail), do: detail
  defp message(%Error{message: message}) when is_binary(message), do: message
  defp message(%Error{reason: reason}), do: to_string(reason)
end
