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
  component Tools.GenerateImage

  @impl true
  def server_tools(tools, _frame) do
    case Extensions.image_models() do
      [] -> Enum.reject(tools, &(&1.handler == Tools.GenerateImage))
      models -> Enum.map(tools, &describe(&1, models))
    end
  end

  defp describe(%{handler: Tools.GenerateImage} = tool, models),
    do: Tools.GenerateImage.describe(tool, models)

  defp describe(tool, _models), do: tool
end
