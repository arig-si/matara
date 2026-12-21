defmodule MataraWeb.WorkItemMcp.Tools.Reject do
  @moduledoc "Reject the result of a Work Item you created, giving a reason. It is started again for a new attempt. Returns the Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :work_item_id, :string,
      required: true,
      regex: ~r/^wi_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Id of a Work Item you created, as create_work_item returns it."

    field :reason, :string,
      required: true,
      description: "Why the result is rejected."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, &WorkItems.act(&1, params.work_item_id, "reject", params))
  end
end
