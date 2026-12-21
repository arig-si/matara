defmodule MataraWeb.WorkItemMcp.Tools.Retry do
  @moduledoc "Ask for a Work Item you created to be started again as it is. Returns the Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :work_item_id, :string,
      required: true,
      regex: ~r/^wi_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Id of a Work Item you created, as create_work_item returns it."

    field :reason, :string, description: "Why it is started again."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, &WorkItems.act(&1, params.work_item_id, "retry", params))
  end
end
