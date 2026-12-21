defmodule MataraWeb.WorkItemMcp.Server do
  @moduledoc false

  use Anubis.Server,
    name: "matara",
    version: "0.3.0",
    capabilities: [:tools],
    protocol_versions: ~w(2025-03-26 2025-06-18 2025-11-25)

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

  @impl Anubis.Server
  def server_instructions(%{assigns: %{current_scope: %{subject_id: id}}}) do
    "The work item tools of Matara for Work Item #{id}. You are the Station that supplies it: read it with work_item, review it in its handoff and commit_work_item or push_back, send work to the Stations below you with create_work_item, and reply to their push backs with amend_work_item. Use ask to send a question or a direction. Check inbox for Asks, answers and results, share code through the Work Order's git Repositories (create_repository, repositories), and finish with return_result."
  end
end
