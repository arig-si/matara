defmodule MataraWeb.WorkItemMcp.Server do
  @moduledoc false

  use Anubis.Server,
    name: "matara",
    version: "0.3.0",
    capabilities: [:tools],
    protocol_versions: ~w(2025-03-26 2025-06-18 2025-11-25)

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Anubis.Server.Component.Tool
  alias Matara.Execution
  alias Matara.Extensions
  alias MataraWeb.WorkItemMcp.Tools

  component Tools.WorkItem
  component Tools.WorkOrder
  component Tools.Stations
  component Tools.CreateWorkItem
  component Tools.CommitWorkItem
  component Tools.PushBack
  component Tools.AmendWorkItem
  component Tools.CreateRepository
  component Tools.Repositories
  component Tools.UpsertWorkPlan
  component Tools.GetWorkPlan
  component Tools.ReturnResult
  component Tools.Accept
  component Tools.Reject
  component Tools.Cancel
  component Tools.Retry
  component Tools.Budget
  component Tools.AddBudget
  component Tools.Ask
  component Tools.Answer
  component Tools.Inbox
  component Tools.ListMediaModels
  component Tools.GetMediaModel
  component Tools.GenerateMedia
  component Tools.WebSearch
  component Tools.WebFetch
  component Tools.Decide

  @media_tools [Tools.ListMediaModels, Tools.GetMediaModel, Tools.GenerateMedia]
  @web_tools %{Tools.WebSearch => :search, Tools.WebFetch => :fetch}

  @impl true
  def server_tools(tools, frame) do
    tools
    |> offer_media_tools(Extensions.media_model_extensions())
    |> describe_web_tools(frame.assigns)
    |> describe_decide(frame.assigns)
    |> offer_extension_tools(frame.assigns)
  end

  @impl true
  def handle_tool_call(name, arguments, frame) do
    tool = Enum.find(frame.assigns.extension_tools, &(&1.offered_as == name))

    reply(frame, fn scope ->
      with {:ok, result} <-
             Execution.call_extension_tool(scope, scope.subject_id, tool, arguments),
           do: {:ok, readable(result)}
    end)
  end

  defp readable(result) when is_map(result) or is_binary(result), do: result
  defp readable(result), do: JSON.encode!(result)

  defp offer_extension_tools(tools, %{extension_tools: extension_tools}) do
    tools ++
      for tool <- extension_tools do
        %Tool{
          name: tool.offered_as,
          title: tool.offered_as,
          description: tool.description,
          input_schema: tool.input_schema,
          validate_input: &{:ok, &1}
        }
      end
  end

  defp offer_extension_tools(tools, _calling), do: tools

  defp offer_media_tools(tools, []), do: Enum.reject(tools, &(&1.handler in @media_tools))
  defp offer_media_tools(tools, _extensions), do: tools

  defp describe_web_tools(tools, %{web_provider_names: names}) do
    Enum.map(tools, fn tool ->
      case Map.fetch(@web_tools, tool.handler) do
        {:ok, capability} ->
          %{tool | description: "#{tool.description} #{available(names[capability])}"}

        :error ->
          tool
      end
    end)
  end

  defp describe_web_tools(tools, _calling), do: tools

  defp describe_decide(tools, %{decision_providers: providers}) do
    names = Enum.map(providers, &"#{&1.name} (#{accepted(&1)})")

    Enum.map(tools, fn
      %{handler: Tools.Decide} = tool ->
        %{tool | description: "#{tool.description} #{available(names)}"}

      tool ->
        tool
    end)
  end

  defp describe_decide(tools, _calling), do: tools

  defp accepted(%{images: true, video: true}), do: "images, video"
  defp accepted(%{images: true}), do: "images"
  defp accepted(%{video: true}), do: "video"
  defp accepted(_provider), do: "text only"

  defp available([]), do: "No provider is available now."
  defp available(names), do: "Providers available now: #{Enum.join(names, ", ")}."
end
