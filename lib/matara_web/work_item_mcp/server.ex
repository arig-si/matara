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
    |> offer_web_tools(frame.assigns)
  end

  defp offer_media_tools(tools, []), do: Enum.reject(tools, &(&1.handler in @media_tools))
  defp offer_media_tools(tools, _extensions), do: tools

  defp offer_web_tools(tools, %{web_provider_names: names}) do
    Enum.flat_map(tools, fn tool ->
      case Map.fetch(@web_tools, tool.handler) do
        {:ok, capability} -> name_providers(tool, names[capability])
        :error -> [tool]
      end
    end)
  end

  defp offer_web_tools(tools, _calling), do: tools

  defp name_providers(_tool, []), do: []

  defp name_providers(tool, names) do
    providers = Enum.join(names, ", ")
    [%{tool | description: "#{tool.description} Providers available now: #{providers}."}]
  end
end
