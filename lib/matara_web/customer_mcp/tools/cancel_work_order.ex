defmodule MataraWeb.CustomerMcp.Tools.CancelWorkOrder do
  @moduledoc "Cancel this Work Order and its open descendants. Optionally give a reason. Returns the Work Order."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias MataraWeb.CustomerMcp.WorkOrders

  schema do
    field :work_order_id, :string,
      required: true,
      regex: ~r/^wo_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Work Order id, the id that create_work_order returns."

    field :reason, :string,
      description:
        "Reason for cancelling the Work Order. A blank reason counts as omitted. Maximum 100000 grapheme clusters."
  end

  @impl true
  def execute(params, frame) do
    result = WorkOrders.act(frame.assigns.current_scope, "cancel", params)
    {:reply, tool_response(result, frame), frame}
  end
end
