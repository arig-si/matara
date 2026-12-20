defmodule MataraWeb.CustomerMcp.Tools.RejectWorkOrder do
  @moduledoc "Reject the current delivery of a Work Order in in_review with a reason explaining what to change. Returns the Work Order."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias MataraWeb.CustomerMcp.WorkOrders

  schema do
    field :work_order_id, :string,
      required: true,
      regex: ~r/^wo_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Work Order id, the id that create_work_order returns."

    field :reason, :string,
      required: true,
      description:
        "Explanation of what should change in the next attempt. Must contain a non-whitespace character. Maximum 100000 grapheme clusters."
  end

  @impl true
  def execute(params, frame) do
    result = WorkOrders.act(frame.assigns.current_scope, "reject", params)
    {:reply, tool_response(result, frame), frame}
  end
end
