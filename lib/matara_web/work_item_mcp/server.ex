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

  @media_tools [Tools.ListMediaModels, Tools.GetMediaModel, Tools.GenerateMedia]

  @impl true
  def server_tools(tools, _frame) do
    if Extensions.media_model_extensions() == [],
      do: Enum.reject(tools, &(&1.handler in @media_tools)),
      else: tools
  end
end
