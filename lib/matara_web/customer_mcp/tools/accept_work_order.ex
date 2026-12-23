defmodule MataraWeb.CustomerMcp.Tools.AcceptWorkOrder do
  @moduledoc "Accept the current delivery of a Work Order in in_review. Open descendants that returned a result are accepted, the rest cancelled. Returns the Work Order."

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
    result = WorkOrders.act(frame.assigns.current_scope, "accept", params)
    {:reply, tool_response(result, frame), frame}
  end
end
