defmodule MataraWeb.WorkItemMcp.Server do
  @moduledoc false

  use Anubis.Server,
    name: "matara",
    version: "0.3.0",
    capabilities: [:tools],
    protocol_versions: ~w(2025-03-26 2025-06-18 2025-11-25)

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

  @media_tools [Tools.ListMediaModels, Tools.GetMediaModel, Tools.GenerateMedia]
  @web_tools %{Tools.WebSearch => :search, Tools.WebFetch => :fetch}

  @impl true
  def server_tools(tools, frame) do
    tools
    |> offer_media_tools(Extensions.media_model_extensions())
    |> describe_web_tools(frame.assigns)
  end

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

  defp available([]), do: "No provider is available now."
  defp available(names), do: "Providers available now: #{Enum.join(names, ", ")}."
end
