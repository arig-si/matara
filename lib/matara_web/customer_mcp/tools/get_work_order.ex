defmodule MataraWeb.CustomerMcp.Tools.GetWorkOrder do
  @moduledoc "Inspect a Work Order by work_order_id. Read root.commitment and the full root.result. In needs_you, use asks.data[].ask_id with answer to respond to a question or direction, reply to a push_back with amend_work_order, and handle a paused budget with add_budget. For review, inspect the result for the current attempt, then accept_work_order or reject_work_order. ApprovalRequests are decided in Matara's CLI, REST or web UI. trouble identifies affected Work Items. Each page has its own next_after."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias MataraWeb.CustomerMcp.Snapshot

  schema do
    field :work_order_id, :string,
      required: true,
      regex: ~r/^wo_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Work Order id returned as work_order_id by create_work_order."

    field :limit, :integer,
      min: 1,
      max: 100,
      default: 50,
      description: "Number of entries per page, from 1 to 100. Defaults to 50."

    field :asks_after, :string,
      regex: ~r/^ask_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Ask id from needs_you.asks.next_after. Exclusive cursor."

    field :approvals_after, :string,
      regex: ~r/^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$/,
      description:
        "ApprovalRequest UUID from needs_you.approval_requests.next_after. Exclusive cursor."

    field :trouble_after, :string,
      regex: ~r/^wi_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Work Item id from trouble.next_after. Exclusive cursor."
  end

  @impl true
  def execute(params, frame) do
    result = Snapshot.get(frame.assigns.current_scope, params)
    {:reply, tool_response(result, frame), frame}
  rescue
    Ecto.NoResultsError -> {:reply, tool_response({:error, :not_found}, frame), frame}
  end
end
