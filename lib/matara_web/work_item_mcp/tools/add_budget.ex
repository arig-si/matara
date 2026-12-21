defmodule MataraWeb.WorkItemMcp.Tools.AddBudget do
  @moduledoc "Move budget from your Work Item to a Work Item you created. Returns the Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :work_item_id, :string,
      required: true,
      regex: ~r/^wi_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Id of a Work Item you created, as create_work_item returns it."

    field :amount_nano, :integer,
      required: true,
      min: 1,
      max: 9_223_372_036_854_775_807,
      description: "Positive amount in nanodollars (1 USD is 1 billion)."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, fn scope ->
      WorkItems.act(scope, params.work_item_id, "change_budget", %{
        work_item_id: params.work_item_id,
        delta_nano: params.amount_nano
      })
    end)
  end
end
