defmodule MataraWeb.WorkItemMcp.Tools.Cancel do
  @moduledoc "Cancel a Work Item you created and its open descendants. Returns the Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :work_item_id, :string,
      required: true,
      regex: ~r/^wi_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Id of a Work Item you created, as create_work_item returns it."

    field :reason, :string, description: "Why it is cancelled."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, &WorkItems.act(&1, params.work_item_id, "cancel", params))
  end
end
