defmodule MataraWeb.CustomerMcp.Tools.AddBudget do
  @moduledoc "Change the root budget by delta_nano, a signed nonzero number of nanodollars. To resume a budget pause, raise the budget above the current spent_nano. Returns the Work Order; inspect the state in root_work_item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias MataraWeb.CustomerMcp.WorkOrders

  schema do
    field :work_order_id, :string,
      required: true,
      regex: ~r/^wo_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Work Order id, the id that create_work_order returns."

    field :delta_nano, :integer,
      required: true,
      min: -9_223_372_036_854_775_808,
      max: 9_223_372_036_854_775_807,
      description: "Nonzero change in nanodollars. Negative values reduce the budget."
  end

  @impl true
  def execute(params, frame) do
    result = WorkOrders.act(frame.assigns.current_scope, "change_budget", params)
    {:reply, tool_response(result, frame), frame}
  end
end
