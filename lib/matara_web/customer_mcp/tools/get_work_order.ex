defmodule MataraWeb.CustomerMcp.Tools.GetWorkOrder do
  @moduledoc "Get a Work Order by work_order_id: id, revision_id, floor_id, root_work_item_id, submitted_by, customer_id, due_on and root_work_item, its root Work Item with title, acceptance, state, budget, Blockers and attachments."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias MataraWeb.CustomerMcp.WorkOrders

  schema do
    field :work_order_id, :string,
      required: true,
      regex: ~r/^wo_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Work Order id, the id that create_work_order returns."
  end

  @impl true
  def execute(params, frame) do
    result = WorkOrders.get(frame.assigns.current_scope, params.work_order_id)
    {:reply, tool_response(result, frame), frame}
  end
end
